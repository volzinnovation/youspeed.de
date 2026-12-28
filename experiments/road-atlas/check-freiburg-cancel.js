'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {fork,spawnSync} = require('node:child_process')
const {DatabaseSync} = require('node:sqlite')
const {attempt} = require('./freiburg-restart')
const {recover} = require('./freiburg-readback')
const {setup,inspect,review,cancel} = require('./freiburg-receipt')
const {exercise,report} = require('./freiburg-cancel')
const cut = 4244000
const never = ()=>assert.fail('Closed job requested a new observation')
const bytes = ([file,driver])=>[file,driver].map(p=>fs.readFileSync(p))
function sql(file,cmd) {
  const db = new DatabaseSync(file)
  try {db.exec(cmd)} finally {db.close()}
}

function cases(root) {
  const data = exercise(root)
  assert.deepEqual(data.times,[[4099999],[cut],[cut+1],[cut+2],
    [4099999,cut],[4099999,cut+1],[4099998,cut]])
  assert.deepEqual(data.rows,data.times.map(times=>{
    const outcomes = times.map(t=>t<4100000?'unsupported':t+313*12000>8000000?'deadline':'released')
    if (times.length===1) outcomes.push(null)
    const released = outcomes.includes('released')
    const decision = released?'too-late':'cancelled'
    const after = released?'spent':'cancelled'
    return {outcomes,before:released?'spent':'open',after,decision,retry:decision,next:after,
      older:times.length===1?null:'stale',other:'conflict'}
  }))
  assert.equal(data.twin,'conflict')
  assert.match(report(data),/Fall 2 · Nord vergeben, Süd kein Eintrag · Vergabe bleibt bestehen/)
}

function lostReply(job,at,expected) {
  const [file,driver,initial] = job
  assert.throws(()=>review(...job),RangeError)
  const copy = attempt(file,initial,'south',()=>at,driver).copy
  const request = review(...job)
  const another = review(file,driver,copy)
  const pre = bytes(job)
  const mixed = JSON.parse(request)
  mixed.id = JSON.parse(another).id
  for (const bad of [request+' ',JSON.stringify(mixed),JSON.stringify({...mixed,extra:true})]) {
    assert.equal(cancel(...job,bad),'conflict')
  }
  for (const bad of [null,{},'null','{','x'.repeat(4097)]) assert.throws(()=>cancel(...job,bad),RangeError)
  assert.deepEqual(bytes(job),pre)

  // The actual cancelling process exits after commit without replying.
  const child = spawnSync(process.execPath,['-e',
    "require('./freiburg-receipt').cancel(...JSON.parse(require('node:fs').readFileSync(0,'utf8')))"],
    {cwd:__dirname,encoding:'utf8',input:JSON.stringify([...job,request])})
  assert.equal(child.status,0,child.stderr)
  assert.equal(child.stdout,'')
  const post = bytes(job)
  const state = expected==='too-late'?'spent':'cancelled'
  assert.deepEqual(inspect(...job),{state,outcomes:[null,at===cut?'released':'unsupported'],cancellation:expected})
  assert.equal(cancel(file,driver,copy,request),expected)
  assert.equal(cancel(...job,another),'conflict')
  assert.throws(()=>review(...job),RangeError)
  assert.throws(()=>recover(file,copy),RangeError)
  assert.throws(()=>attempt(file,initial,'north',never),RangeError)
  for (const team of ['south','north']) {
    const saved = attempt(file,initial,team,never,driver)
    assert.deepEqual(saved,{copy,released:Number(at===cut),result:{reason:state,selected:null,finishUs:null}})
  }
  assert.deepEqual(bytes(job),post)

  // Either stale journal alone invalidates even the exact original ticket.
  for (const i of [0,1]) {
    fs.writeFileSync(job[i],pre[i])
    assert.deepEqual(inspect(...job),{state:'unknown',outcomes:null})
    assert.throws(()=>cancel(...job,request),RangeError)
    assert.throws(()=>attempt(file,initial,'north',never,driver),RangeError)
    fs.writeFileSync(job[i],post[i])
  }
  assert.equal(cancel(...job,request),expected)
  if (state==='cancelled') {
    // Both copies rewound together hide the cancellation. A reply is no
    // substitute for retaining the current record outside the restore.
    for (const i of [0,1]) fs.writeFileSync(job[i],pre[i])
    assert.equal(inspect(...job).state,'open')
    assert.equal(attempt(file,initial,'north',()=>cut,driver).result.reason,'released')
    assert.equal(cancel(...job,request),'stale')
  }
}

function failWrite(job) {
  const [file,driver,initial] = job
  attempt(file,initial,'north',()=>4099999,driver)
  const pending = review(...job)
  sql(driver,"CREATE TRIGGER fault AFTER UPDATE ON receipt BEGIN SELECT RAISE(FAIL,'interrupted'); END")
  assert.throws(()=>cancel(...job,pending),/interrupted/)
  assert.deepEqual(inspect(...job),{state:'open',outcomes:['unsupported',null]})
  sql(driver,'DROP TRIGGER fault')
  let whileWaiting
  attempt(file,initial,'south',()=>{
    whileWaiting = review(...job)
    return cut+1
  },driver)
  const before = bytes(job)
  for (const old of [pending,whileWaiting]) assert.equal(cancel(...job,old),'stale')
  assert.deepEqual(bytes(job),before)
  const current = review(...job)
  assert.equal(cancel(...job,current),'cancelled')
  sql(file,"UPDATE cancellation SET id='00000000-0000-0000-0000-000000000000'")
  assert.equal(inspect(...job).state,'unknown')
  assert.throws(()=>cancel(...job,current),RangeError)
  assert.throws(()=>attempt(file,initial,'south',never,driver),RangeError)
}

function launch() {
  const worker = fork(__filename,['worker'],{stdio:['ignore','ignore','inherit','ipc']})
  let answer
  const ready = new Promise((resolve,reject)=>{
    worker.once('error',reject)
    worker.once('message',resolve)
    worker.once('exit',()=>reject(Error('worker unavailable')))
  })
  const done = new Promise((resolve,reject)=>{
    worker.on('message',msg=>{answer=msg})
    worker.once('exit',code=>code===0?resolve(answer):reject(Error('worker failed')))
  })
  return {ready,done,go:params=>worker.send(params)}
}

async function race(job,mode) {
  const [file,driver,initial] = job
  attempt(file,initial,'north',()=>4099999,driver)
  const request = review(...job)
  const other = mode==='release'?null:mode==='distinct'?review(...job):request
  const left = launch(), right = launch()
  await Promise.all([left.ready,right.ready])
  left.go({job,request})
  right.go({job,request:other})
  const replies = await Promise.all([left.done,right.done])
  if (mode==='distinct') {
    assert.deepEqual([...replies].sort(),['cancelled','conflict'])
    assert.equal(inspect(...job).state,'cancelled')
  } else if (mode==='release' && replies[1]==='released') {
    assert.deepEqual(replies,['stale','released'])
    assert.equal(inspect(...job).state,'spent')
    assert.equal(cancel(...job,review(...job)),'too-late')
  } else {
    assert.deepEqual(replies,['cancelled','cancelled'])
    assert.equal(inspect(...job).state,'cancelled')
  }
  assert.equal(cancel(...job,request),replies[0])
  if (other) assert.equal(cancel(...job,other),replies[1])
}

async function verify() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-cancel-test-'))
  const fresh = ()=>{
    const {file,driver,initial} = setup(fs.mkdtempSync(path.join(root,'case-')))
    return [file,driver,initial]
  }
  try {
    cases(root)
    lostReply(fresh(),4099999,'cancelled')
    lostReply(fresh(),cut,'too-late')
    failWrite(fresh())
    for (const mode of ['release','same','distinct']) await race(fresh(),mode)
    console.log({histories:7,closed:4,spent:3,stale:3,conflicts:7,twin:'conflict',lostReplies:2,races:3})
  } finally {fs.rmSync(root,{recursive:true})}
}

if (process.argv[2]==='worker' && process.send) {
  process.once('message',({job,request})=>{
    const [file,driver,initial] = job
    const value = request===null?attempt(file,initial,'south',()=>cut,driver).result.reason:cancel(...job,request)
    process.send(value)
    process.disconnect()
  })
  process.send('ready')
} else verify().catch(err=>{console.error(err);process.exitCode=1})
