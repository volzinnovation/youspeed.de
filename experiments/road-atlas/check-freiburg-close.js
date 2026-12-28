'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {DatabaseSync} = require('node:sqlite')
const {fork,spawnSync} = require('node:child_process')
const {once} = require('node:events')
const {setup,review,cancel,retry,inspect,successorDesk} = require('./freiburg-receipt')
const {attempt} = require('./freiburg-restart')
const {approve,reissue,claim} = require('./freiburg-reissue')
const {trial,exercise,report} = require('./freiburg-close')
const at = 4244000
const terms = {deadlineUs:9000000,withdrawUs:at,reserveUs:at+1}
const args = ({file,driver,initial})=>[file,driver,initial]
const bytes = ({file,driver})=>[fs.readFileSync(file),fs.readFileSync(driver)]
const never = ()=>assert.fail('Closed register sampled the clock')

function prepare(root,settings=terms) {
  const folder = fs.mkdtempSync(path.join(root,'case-'))
  const first = setup(folder)
  attempt(first.file,first.initial,'north',()=>4000000,first.driver)
  const original = review(...args(first))
  assert.equal(cancel(...args(first),original),'cancelled')
  const input = [folder,first.initial,original,settings]
  const job = [...input,approve(...input)]
  const next = reissue(...job)
  return {first,original,job,next,desk:successorDesk(...job)}
}

function cases(root) {
  const data = exercise(root)
  assert.deepEqual(fs.readdirSync(root),[])
  assert.equal(data.synthetic,true)
  assert.match(data.attribution,/OpenStreetMap contributors/)
  assert.match(report(data),/Fall 4 .*Süd zu spät · Auftrag offen · Kein Versuch übrig · storniert/)
  assert.deepEqual(data.rows.map(row=>row.outcomes),[
    [],['unsupported'],['unsupported','released'],['unsupported','deadline'],
    ['unsupported','unsupported'],['released']
  ])
  assert.deepEqual(data.rows.map(row=>row.remaining),[['north','south'],['south'],[],[],[],[]])
  for (const [i,row] of data.rows.entries()) {
    const spent = i===2 || i===5
    assert.equal(row.state,spent?'spent':'open')
    assert.equal(row.final,spent?'spent':'cancelled')
    assert.equal(row.decision,spent?'too-late':'cancelled')
    assert.equal(row.replay,row.decision)
    assert.equal(row.original,'cancelled')
    assert.deepEqual(row.attempts,[at,at+1].slice(0,row.outcomes.length))
  }
  assert.doesNotMatch(JSON.stringify(data),/approval|checksum|edition|request|\.db/)
  for (const count of [3,-1,false,'1',1.5,null])
    assert.throws(()=>trial(9000000,at,null,at,count,root),RangeError)
}

function prefixes(root) {
  const {job,first,original,next,desk} = prepare(root,{...terms,reserveUs:null})
  const empty = desk.read()
  assert.throws(()=>review(...args(next)),RangeError)
  assert.throws(()=>desk.recover(empty.request),RangeError)
  const foreign = prepare(root,job[3]).desk.read().request
  const start = bytes(next)
  for (const bad of [foreign,original,empty.request+' ']) {
    assert.equal(desk.submit(bad),'conflict')
    assert.equal(desk.recover(bad),'conflict')
  }
  for (const bad of [null,'{',{},'x'.repeat(4097)]) assert.throws(()=>desk.submit(bad),RangeError)
  const crossed = successorDesk(...job.slice(0,4),approve(...job.slice(0,4)))
  const wrong = successorDesk(...job.slice(0,3),terms,job[4])
  for (const other of [crossed,wrong]) {
    assert.throws(()=>other.read(),RangeError)
    assert.throws(()=>other.submit(empty.request),RangeError)
  }
  assert.deepEqual(bytes(next),start)

  // South can be first. Remaining attempts come from the team names,
  // not from removing an arbitrary prefix of the list.
  claim(...job,'south',()=>at)
  const one = desk.read()
  assert.deepEqual(one.remaining,['north'])
  assert.deepEqual(one.outcomes,[null,'unsupported'])
  assert.equal(desk.submit(empty.request),'stale')
  const oldStyle = review(...args(next))
  assert.equal(desk.submit(oldStyle),'conflict')
  assert.equal(cancel(...args(next),one.request),'conflict')
  claim(...job,'north',()=>at+1)
  const prior = bytes(next)
  for (const ticket of [empty.request,one.request]) {
    assert.equal(desk.submit(ticket),'stale')
    assert.equal(desk.recover(ticket),'stale')
  }
  assert.deepEqual(bytes(next),prior)
  const two = desk.read(), concurrent = desk.read()
  assert.equal(two.state,'open')
  assert.deepEqual(two.remaining,[])
  assert.equal(desk.submit(two.request),'cancelled')
  assert.equal(desk.submit(concurrent.request),'conflict')
  assert.equal(desk.recover(concurrent.request),'conflict')
  assert.equal(desk.recover(two.request),'cancelled')
  assert.equal(retry(...args(first),original),'cancelled')
  assert.equal(retry(...args(next),original),'stale')
}

function restart(root,n) {
  const {job,first,next,desk} = prepare(root)
  if (n) claim(...job,'north',()=>at)
  if (n===2) claim(...job,'south',()=>at+1)
  const current = desk.read()
  const earlier = bytes(next), original = bytes(first)
  const child = spawnSync(process.execPath,['-e',`
    const {job,ticket} = JSON.parse(require('node:fs').readFileSync(0,'utf8'))
    require('./freiburg-receipt').successorDesk(...job).submit(ticket)
  `],{cwd:__dirname,encoding:'utf8',input:JSON.stringify({job,ticket:current.request})})
  assert.equal(child.status,0,child.stderr)
  assert.equal(child.stdout,'')
  const committed = bytes(next)
  const expected = n===2?'too-late':'cancelled'
  const final = n===2?'spent':'cancelled'
  const again = successorDesk(...job)
  assert.deepEqual(again.read(),{state:final,outcomes:current.outcomes,
    remaining:[],request:null,cancellation:expected})
  assert.equal(again.recover(current.request),expected)
  assert.equal(again.submit(current.request),expected)
  for (const team of ['north','south']) assert.equal(claim(...job,team,never).result.reason,final)
  assert.throws(()=>reissue(...job),{code:'EEXIST'})
  assert.throws(()=>reissue(...job.slice(0,3)),{code:'EEXIST'})
  assert.throws(()=>reissue(path.dirname(next.file),next.initial,current.request),RangeError)
  assert.deepEqual(bytes(first),original)
  assert.deepEqual(bytes(next),committed)

  for (const [i,file] of [next.file,next.driver].entries()) {
    fs.writeFileSync(file,earlier[i])
    assert.equal(inspect(...args(next)).state,'unknown')
    assert.throws(()=>again.recover(current.request),RangeError)
    assert.throws(()=>again.submit(current.request),RangeError)
    assert.throws(()=>claim(...job,'north',never),RangeError)
    fs.writeFileSync(file,committed[i])
  }
  assert.equal(again.recover(current.request),expected)
}

function interrupt(root) {
  const {next,desk} = prepare(root)
  const {request} = desk.read()
  const sql = command=>{
    const db = new DatabaseSync(next.driver)
    try {db.exec(command)} finally {db.close()}
  }
  sql("CREATE TRIGGER fault AFTER UPDATE ON receipt BEGIN SELECT RAISE(FAIL,'interrupted'); END")
  assert.throws(()=>desk.submit(request),/interrupted/)
  sql('DROP TRIGGER fault')
  assert.deepEqual(desk.read().remaining,['north','south'])
  assert.throws(()=>desk.recover(request),RangeError)
  assert.equal(desk.submit(request),'cancelled')
}

async function race(root,between) {
  const {job,desk} = prepare(root,between?terms:{...terms,reserveUs:at})
  if (between) claim(...job,'north',()=>at)
  const {request} = desk.read()
  const team = between?'south':'north'
  const workers = [request,null].map(ticket=>{
    const child = fork(__filename,['worker'],{stdio:['ignore','ignore','inherit','ipc']})
    return {child,ticket,ready:once(child,'message'),done:once(child,'exit')}
  })
  await Promise.all(workers.map(w=>w.ready))
  const replies = workers.map(w=>once(w.child,'message'))
  for (const w of workers) w.child.send({job,ticket:w.ticket,team})
  assert.deepEqual(await Promise.all(workers.map(w=>w.done)),[[0,null],[0,null]])
  const [[stop],[result]] = await Promise.all(replies)
  assert.equal(desk.recover(request),stop)
  if (result==='released') {
    assert.equal(stop,'stale')
    assert.equal(desk.submit(desk.read().request),'too-late')
    assert.equal(desk.read().state,'spent')
  } else {
    assert.deepEqual([stop,result],['cancelled','cancelled'])
    assert.equal(desk.read().state,'cancelled')
  }
}

async function check() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-check-close-'))
  try {
    cases(root)
    prefixes(root)
    for (const n of [0,1,2]) restart(root,n)
    interrupt(root)
    await race(root,false)
    await race(root,true)
    console.log({histories:6,openWithoutAttemptsLeft:2,restarts:3,oneFileRollbacks:6,races:2})
  } finally {fs.rmSync(root,{recursive:true})}
}

if (process.argv[2]==='worker' && process.send) {
  process.once('message',({job,ticket,team})=>{
    const reply = ticket?successorDesk(...job).submit(ticket):
      claim(...job,team,()=>team==='north'?at:at+1).result.reason
    process.send(reply)
    process.disconnect()
  })
  process.send('ready')
} else check().catch(err=>{console.error(err);process.exitCode=1})
