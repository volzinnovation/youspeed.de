'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {once} = require('node:events')
const {DatabaseSync} = require('node:sqlite')
const {fork,spawnSync} = require('node:child_process')
const {attempt} = require('./freiburg-restart')
const {setup,inspect,review,cancel,retry} = require('./freiburg-receipt')
const {reissue,reopen,exercise,report} = require('./freiburg-reissue')
const cut = 4244000, early = 4099999
const args = ({file,driver,initial})=>[file,driver,initial]
const claim = ({file,initial,driver},time)=>attempt(file,initial,'north',()=>time,driver)
const bytes = job=>[job.file,job.driver].map(p=>fs.readFileSync(p))
const never = ()=>assert.fail('Spent assignment tried to obtain a new time')
const reserved = {code:'EEXIST'}

function matrix(root) {
  const data = exercise(root)
  assert.deepEqual(data.times,[[early],[cut],[cut+1],[cut+2],[early,cut],[early,cut+1],[early-1,cut]])
  assert.deepEqual(data.rows,data.times.map(times=>{
    const released = times.some(t=>t>=4100000 && t+31300*3600/30<=8000000)
    return released?
      {prior:'spent',replacement:false,retry:'too-late',cross:null,after:null,fresh:null,final:null}:
      {prior:'cancelled',replacement:true,retry:'cancelled',cross:'stale',after:'stale',fresh:'too-late',final:'spent'}
  }))
  assert.match(report(data),/Fall 2 · Alt bereits vergeben · Kein Ersatzauftrag/)
  assert.match(report(data),/Fall 3 · Alt storniert · Neu vergeben · Neues Storno zu spät/)
  assert.deepEqual(fs.readdirSync(root),[])
}

function prepare(root,at=early,...schedule) {
  const folder = fs.mkdtempSync(path.join(root,'case-'))
  const first = setup(folder,...schedule)
  claim(first,at)
  const request = review(...args(first))
  return {folder,first,request,input:[folder,first.initial,request]}
}

function authorization(root) {
  const a = prepare(root), b = prepare(root), spent = prepare(root,cut)
  const previous = bytes(a.first)
  assert.throws(()=>reissue(...a.input),RangeError)
  assert.throws(()=>retry(...args(a.first),a.request),RangeError)
  assert.deepEqual(bytes(a.first),previous)
  assert.throws(()=>reissue(...spent.input),RangeError)
  assert.equal(cancel(...args(spent.first),spent.request),'too-late')
  assert.equal(reissue(...spent.input),null)
  assert.equal(fs.existsSync(path.join(spent.folder,'successor')),false)

  const other = review(...args(a.first))
  assert.equal(cancel(...args(a.first),a.request),'cancelled')
  assert.equal(cancel(...args(b.first),b.request),'cancelled')
  const closed = bytes(a.first)
  for (const invalid of [b.request,other,a.request+' ','{','{}','x'.repeat(4097),null]) {
    assert.throws(()=>reissue(a.folder,a.first.initial,invalid),RangeError)
  }
  assert.equal(fs.existsSync(path.join(a.folder,'successor')),false)
  const next = reissue(...a.input)
  assert.throws(()=>reissue(...a.input),reserved)
  const start = bytes(next)
  assert.deepEqual(inspect(...args(next)),{state:'open',outcomes:[null,null]})
  assert.equal(retry(...args(next),a.request),'stale')
  assert.throws(()=>cancel(...args(next),a.request),RangeError)
  assert.deepEqual(bytes(next),start)

  // Same driver, team, times, deadlines and decisions. Even their local
  // checklists agree once the opaque job labels are removed.
  claim(next,early)
  const fresh = review(...args(next))
  const [old,now] = [a.request,fresh].map(s=>JSON.parse(s).prior)
  assert.notEqual(old.job.id,now.job.id)
  assert.deepEqual({...now.job,id:old.job.id},old.job)
  assert.equal(old.driver,now.driver)
  assert.deepEqual(old.attempts.map(({edition,...r})=>r),now.attempts.map(({edition,...r})=>r))
  const before = bytes(next)
  assert.equal(retry(...args(reopen(...a.input)),a.request),'stale')
  assert.equal(cancel(...args(next),a.request),'conflict')
  assert.equal(retry(...args(a.first),fresh),'stale')
  assert.deepEqual(bytes(next),before)
  assert.equal(cancel(...args(next),fresh),'cancelled')
  assert.equal(retry(...args(reopen(...a.input)),fresh),'cancelled')
  assert.equal(retry(...args(a.first),a.request),'cancelled')
  assert.deepEqual(bytes(a.first),closed)
}

function changedSchedule(root) {
  const a = prepare(root,early,9000000,cut,cut+1)
  cancel(...args(a.first),a.request)
  const next = reissue(...a.input)
  assert.equal(claim(next,cut).result.reason,'unsupported')
  const second = attempt(next.file,next.initial,'south',()=>cut+1,next.driver)
  assert.equal(second.result.selected,'B')
  const saved = reopen(...a.input)
  assert.deepEqual(inspect(...args(saved)),{state:'spent',outcomes:['unsupported','released']})
}

function partial(root) {
  const a = prepare(root)
  cancel(...args(a.first),a.request)
  fs.mkdirSync(path.join(a.folder,'second'),{mode:0o700})
  assert.throws(()=>reissue(...a.input),reserved)
  assert.equal(fs.statSync(path.join(a.folder,'successor')).size,0)
  assert.throws(()=>reopen(...a.input),RangeError)
  assert.throws(()=>reissue(...a.input),reserved)
}

function substituted(root) {
  const a = prepare(root), b = prepare(root)
  const prior = bytes(a.first)
  for (const item of [a,b]) cancel(...args(item.first),item.request)
  const one = reissue(...a.input), two = reissue(...b.input)
  const link = path.join(a.folder,'successor')
  const marker = fs.readFileSync(link)
  const original = bytes(one)
  assert.equal(fs.statSync(link).mode & 0o077,0)
  // Swapping both new files would pass a check against B's sheet alone.
  fs.copyFileSync(two.file,one.file)
  fs.copyFileSync(two.driver,one.driver)
  assert.equal(inspect(one.file,one.driver,two.initial).state,'open')
  assert.throws(()=>reopen(...a.input),RangeError)
  fs.copyFileSync(path.join(b.folder,'successor'),link)
  assert.throws(()=>reopen(...a.input),RangeError)
  fs.writeFileSync(link,marker)
  fs.writeFileSync(one.file,original[0])
  assert.throws(()=>reopen(...a.input),RangeError)
  fs.writeFileSync(one.driver,original[1])
  assert.deepEqual(reopen(...a.input),one)
  // A stale original book must also prevent recovery, even when both
  // replacement records still agree.
  fs.writeFileSync(a.first.driver,prior[1])
  assert.throws(()=>reopen(...a.input),RangeError)
  assert.throws(()=>reissue(...a.input),RangeError)
  assert.deepEqual(bytes(one),original)
}

async function contention(root) {
  const a = prepare(root)
  cancel(...args(a.first),a.request)
  // Reading the answer must work while a writer holds a reserved lock.
  const held = new DatabaseSync(a.first.driver)
  try {
    held.exec('BEGIN IMMEDIATE')
    assert.equal(retry(...args(a.first),a.request),'cancelled')
  } finally {held.close()}

  // The driver book can be locked before the main transaction even
  // begins. Hold its exclusive lock briefly across each attachment.
  const {file,initial,driver} = a.first
  for (const read of [()=>retry(...args(a.first),a.request),
    ()=>attempt(file,initial,'south',never,driver).result.reason]) {
    const child = fork(__filename,['lock'],{stdio:['ignore','ignore','inherit','ipc']})
    const done = once(child,'exit')
    const ready = once(child,'message')
    child.send(driver)
    const [state] = await Promise.race([ready,done])
    if (child.connected) child.send('release')
    try {
      assert.equal(state,'locked')
      assert.equal(read(),'cancelled')
    } finally {assert.deepEqual(await done,[0,null])}
  }
}

function worker() {
  const child = fork(__filename,['worker'],{stdio:['ignore','ignore','inherit','ipc']})
  let answer
  const ready = new Promise((resolve,reject)=>{
    child.once('error',reject)
    child.once('message',resolve)
    child.once('exit',()=>reject(Error('worker unavailable')))
  })
  const done = new Promise((resolve,reject)=>{
    child.on('message',msg=>{answer=msg})
    child.once('exit',code=>code===0?resolve(answer):reject(Error('worker failed')))
  })
  return {ready,done,go:input=>child.send(input)}
}

async function race(root) {
  const a = prepare(root)
  cancel(...args(a.first),a.request)
  const pair = [worker(),worker()]
  await Promise.all(pair.map(w=>w.ready))
  pair.forEach(w=>w.go(a.input))
  const results = await Promise.allSettled(pair.map(w=>w.done))
  assert.deepEqual(results.map(r=>r.value).sort(),['created','reserved'])
  const next = reopen(...a.input)
  // A third process gets the release, then exits without sending the result.
  const child = spawnSync(process.execPath,['-e',`
    const input = JSON.parse(require('node:fs').readFileSync(0,'utf8'))
    const job = require('./freiburg-reissue').reopen(...input)
    require('./freiburg-restart').attempt(job.file,job.initial,'north',()=>4244000,job.driver)
  `],{cwd:__dirname,encoding:'utf8',input:JSON.stringify(a.input)})
  assert.equal(child.status,0,child.stderr)
  assert.equal(child.stdout,'')
  const before = bytes(next)
  const again = reopen(...a.input)
  assert.equal(retry(...args(again),a.request),'stale')
  assert.equal(retry(...args(a.first),a.request),'cancelled')
  assert.equal(attempt(again.file,again.initial,'south',never,again.driver).result.reason,'spent')
  assert.deepEqual(bytes(again),before)
  assert.equal(cancel(...args(again),review(...args(again))),'too-late')
  assert.equal(inspect(...args(reopen(...a.input))).state,'spent')
  assert.throws(()=>reissue(...a.input),reserved)
}

async function verify() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-reissue-test-'))
  try {
    matrix(root)
    authorization(root)
    changedSchedule(root)
    partial(root)
    substituted(root)
    await contention(root)
    await race(root)
    console.log({histories:7,refused:3,replacements:4,lateRetries:4,lockChecks:3,concurrentWriters:2,successors:1})
  } finally {fs.rmSync(root,{recursive:true})}
}

if (process.argv[2]==='lock' && process.send) {
  process.once('message',driver=>{
    const db = new DatabaseSync(driver)
    db.exec('BEGIN EXCLUSIVE')
    process.once('message',()=>setTimeout(()=>{
      db.close()
      process.disconnect()
    },120))
    process.send('locked')
  })
} else if (process.argv[2]==='worker' && process.send) {
  process.once('message',input=>{
    try {
      assert.ok(reissue(...input))
      process.send('created')
    } catch (e) {
      if (e.code!=='EEXIST') throw e
      process.send('reserved')
    }
    process.disconnect()
  })
  process.send('ready')
} else verify().catch(err=>{console.error(err);process.exitCode=1})
