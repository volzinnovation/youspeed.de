'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {DatabaseSync} = require('node:sqlite')
const {fork,spawnSync} = require('node:child_process')
const {once} = require('node:events')
const {reissue,approve,claim} = require('./freiburg-reissue')
const {act,prepare,trial,exercise,report} = require('./freiburg-cutoff')
const t = 4244000
const terms = {deadlineUs:8000000,withdrawUs:null,reserveUs:null}
const never = ()=>assert.fail('Unnecessary clock read')
const setup = root=>prepare(fs.mkdtempSync(path.join(root,'case-')),terms)
const gate = job=>path.join(job[0],'gate.db')

function examples(root) {
  const data = exercise(root)
  assert.equal(data.rows.length,18)
  assert.doesNotMatch(JSON.stringify(data),/approval|request|checksum|edition|\.db/)
  assert.match(report(data),/ACX .* vergeben · Stopp zu spät/)
  assert.match(report(data),/OpenStreetMap contributors/)
  assert.deepEqual(fs.readdirSync(root),[])
  for (const [i,row] of data.rows.entries()) {
    const {order} = row
    const before = (x,y)=>order.indexOf(x)<order.indexOf(y)
    assert.equal(row.approved,before('A','X'))
    const expected = before('X','C')?'cancelled':before('C','A')?'unregistered':
      ['released','deadline','unsupported'][Math.floor(i/6)]
    assert.equal(row.claim,expected)
    assert.equal(row.decision,expected==='released'?'too-late':'cancelled')
    assert.equal(row.retry,row.decision)
    assert.equal(row.final,expected==='released'?'spent':'cancelled')
  }
  for (const order of ['CXC','XA','ACX ',null,[],123])
    assert.throws(()=>trial(8000000,null,null,t,order,root),RangeError)
}

function gaps(root) {
  const job = setup(root)
  const other = [...job.slice(0,4),approve(...job.slice(0,4))]
  for (const bad of [other,[...job.slice(0,3),{...terms,deadlineUs:1},job[4]]])
    assert.throws(()=>act(bad,'X'),RangeError)
  assert.equal(act(job,'X'),'cancelled')
  assert.throws(()=>reissue(...job),{code:'EEXIST'})
  assert.equal(act(job,'C',never),'cancelled')
  assert.equal(act(job,'A'),'blocked')
  assert.throws(()=>act(other,'X'),RangeError)
  assert.equal(fs.existsSync(path.join(job[0],'second')),false)
  const body = path.join(job[0],'successor')
  fs.writeFileSync(body,'')
  assert.throws(()=>act(job,'X'),RangeError)

  // Simulate exit between the book commit and gate commit, for both A and C.
  const lost = setup(root)
  reissue(...lost)
  for (const task of 'ACX') assert.throws(()=>act(lost,task,never),RangeError)
  const raced = setup(root)
  assert.equal(act(raced,'A'),'registered')
  claim(...raced,'north',()=>t)
  for (const task of 'ACX') assert.throws(()=>act(raced,task,never),RangeError)

  const stopped = setup(root)
  act(stopped,'A')
  act(stopped,'C',()=>t)
  const saved = fs.readFileSync(gate(stopped))
  assert.equal(act(stopped,'X'),'too-late')
  fs.writeFileSync(gate(stopped),saved)
  assert.throws(()=>act(stopped,'X'),RangeError)
}

async function race(root) {
  const job = setup(root)
  const workers = [...'ACXXCA'].map(task=>{
    const child = fork(__filename,['worker'],{silent:true})
    const done = once(child,'exit')
    return {task,child,ready:once(child,'message'),done}
  })
  try {
    await Promise.all(workers.map(w=>w.ready))
    for (const {child,task} of workers) child.send({job,task})
    for (const {done} of workers) assert.deepEqual(await done,[0,null])
    const db = new DatabaseSync(gate(job),{readOnly:true})
    try {
      const rows = db.prepare('SELECT task,answer FROM history ORDER BY n').all()
      assert.equal(rows.length,3)
      const order = rows.map(r=>r.task).join('')
      const expected = trial(8000000,null,null,t,order,root)
      const answers = {A:expected.approved?'registered':'blocked',C:expected.claim,X:expected.decision}
      for (const {task,answer} of rows) {
        assert.equal(answer,answers[task])
        assert.equal(act(job,task,never),answer)
      }
    } finally {db.close()}
  } finally {for (const {child} of workers) if (child.exitCode===null) child.kill()}
}

async function check() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-cutoff-test-'))
  try {
    examples(root)
    gaps(root)
    const job = setup(root)
    for (const task of 'CAX') {
      const result = spawnSync(process.execPath,[__filename,'lost',task],{input:JSON.stringify(job)})
      assert.equal(result.status,42,String(result.stderr))
    }
    assert.equal(act(job,'C',never),'unregistered')
    assert.equal(act(job,'A'),'registered')
    assert.equal(act(job,'X'),'cancelled')
    for (let i=0;i<4;i++) await race(root)
    console.log('18 orders and schedules, three lost replies, four six-process races, interrupted records OK')
  } finally {fs.rmSync(root,{recursive:true})}
}

if (process.argv[2]==='worker' && process.send) {
  process.once('message',({job,task})=>{
    act(job,task,()=>t)
    process.disconnect()
  })
  process.send('ready')
} else if (process.argv[2]==='lost') {
  act(JSON.parse(fs.readFileSync(0,'utf8')),process.argv[3],never)
  process.exit(42)
} else check().catch(err=>{console.error(err);process.exitCode=1})
