'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const {fork} = require('node:child_process')
const {DatabaseSync} = require('node:sqlite')
const {setup,attempt,replay,exercise,report} = require('./freiburg-restart')
const shift = require('./freiburg-shift')
const cut = 4244000
const hidden = reason=>({reason,selected:null,finishUs:null})
const released = (selected,finishUs)=>({reason:'released',selected,finishUs})

// Compare each attempt with arithmetic from the fixed route lengths.
// The delayed withdrawal notice never extends the current evidence.
const {edges} = require('./check-holdouts').snapshot('freiburg')
const cost = i=>edges[i][8]*3600000/edges[i][5]
const a = cost(432), b = cost(263)+cost(694)
assert.deepEqual([a,b],[3756000,4620000])
function expected(t,limit,alternate) {
  if ((t<3900000 || t>=4100000) && (!alternate || t<cut))
    return t+a<=limit?released('A',t+a):hidden('deadline')
  if (alternate && t>cut && t+b<=9000000)
    return t+b<=limit?released('B',t+b):hidden('deadline')
  return hidden('unsupported')
}

function windows() {
  let cases = 0, spent = 0, rescued = 0
  for (const [atUs,secondUs,alternate,limit] of [
    [3899999,3900000,false,8000000],[3900000,4099999,false,8000000],
    [4099999,4100000,false,8000000],[4099999,cut,false,8000000],
    [4099999,cut+1,false,8000000],[cut,cut,false,8000000],
    [cut,cut+1,true,8000000],[cut,cut+1,true,8864000],
    [cut,cut+1,true,8864001],[cut,4380000,true,9000000],
    [cut,4380001,true,9000000],[cut,4544000,true,9000000],
    [cut-1,cut+1,true,9000000],[cut+1,4380000,true,9000000]
  ]) for (const first of ['north','south']) for (const lost of [false,true]) for (const rollback of [false,true]) {
    const result = replay({first,atUs,secondUs,deadlineUs:limit,lost,rollback,
      withdrawUs:alternate?cut:null,reserveUs:alternate?cut+1:null})
    const left = expected(atUs,limit,alternate)
    const right = left.selected?hidden('spent'):expected(secondUs,limit,alternate)
    const attempts = [lost && left.selected?hidden('unconfirmed'):left,right]
    assert.deepEqual(result,{synthetic:true,attempts,released:Number(Boolean(left.selected || right.selected))})
    cases++
    if (left.selected) spent++
    if (right.selected) rescued++
  }
  return {cases,spent,rescued}
}

// Start two independent Node processes against one database. Exchange
// no ticket outcomes between them. The third child commits and goes silent.
function launch(params) {
  const child = fork(__filename,['worker'],{stdio:['ignore','ignore','inherit','ipc']})
  let reply = null
  const ready = new Promise((resolve,reject)=>{
    child.once('error',reject)
    child.once('message',resolve)
    child.once('exit',()=>reject(Error('worker ended before start')))
  })
  const done = new Promise((resolve,reject)=>{
    child.on('message',msg=>{if (msg!=='ready') reply=msg})
    child.once('exit',code=>code===0?resolve(reply):reject(Error('worker failed')))
  })
  return {ready,go:()=>child.send(params),done}
}

async function verify() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-control-'))
  const fresh = ()=>setup(fs.mkdtempSync(path.join(root,'case-')))
  try {
    const {file,initial} = fresh()
    const workers = ['north','south'].map(team=>launch({file,initial,team}))
    await Promise.all(workers.map(w=>w.ready))
    workers.forEach(w=>w.go())
    const replies = await Promise.all(workers.map(w=>w.done))
    assert.deepEqual(replies.sort((x,y)=>x.reason.localeCompare(y.reason)),
      [released('A',8000000),hidden('spent')])

    const lost = fresh()
    const worker = launch({...lost,team:'south',drop:true})
    await worker.ready
    worker.go()
    assert.equal(await worker.done,null)
    const never = ()=>assert.fail('Spent or invalid job requested another observation')
    for (const t of ['north','south']){
      const restored = attempt(lost.file,lost.initial,t,never)
      assert.deepEqual(restored.result,hidden('spent'))
      assert.equal(restored.released,1)
      assert.deepEqual(JSON.parse(restored.copy).tried,['south'])
    }

    // Crash the write after inserting the decision. There must be no
    // approval until commit succeeds. A later attempt needs its own time.
    const fault = fresh()
    const inject = sql=>{
      const db = new DatabaseSync(fault.file)
      try {db.exec(sql)} finally {db.close()}
    }
    inject("CREATE TRIGGER broken AFTER INSERT ON log BEGIN SELECT RAISE(FAIL,'interrupted'); END")
    assert.throws(()=>attempt(fault.file,fault.initial,'north',()=>cut),/interrupted/)
    inject('DROP TRIGGER broken')
    const late = attempt(fault.file,fault.initial,'north',()=>{
      // The time must be sampled under the write lock. Checking at queue
      // entry (cut) would incorrectly have given the operator route A.
      assert.throws(()=>inject('PRAGMA busy_timeout=0; BEGIN IMMEDIATE'),/locked/)
      return cut+1
    })
    assert.deepEqual(late.result,hidden('deadline'))
    assert.equal(late.released,0)
    assert.deepEqual(attempt(fault.file,fault.initial,'north',never).result,hidden('invalid'))
    assert.deepEqual(attempt(fault.file,fault.initial,'south',()=>cut).result,hidden('stale'))

    // A crossed job, former driver, changed deadline or vanished authority
    // cannot supply missing records or release the job.
    const x = fresh()
    const twin = fs.mkdtempSync(path.join(root,'copy-'))
    const similar = path.join(twin,path.basename(path.dirname(x.file)))
    fs.mkdirSync(similar)
    const duplicateName = setup(similar)
    assert.throws(()=>attempt(x.file,duplicateName.initial,'north',never),RangeError)
    for (const changed of [initial,x.initial.replace('"driver":2','"driver":1'),
      x.initial.replace('8000000','9000000'),x.initial.slice(1)])
      assert.throws(()=>attempt(x.file,changed,'south',never),RangeError)
    fs.renameSync(x.file,x.file+'.saved')
    assert.throws(()=>attempt(x.file,x.initial,'south',never),{code:'ENOENT'})
    assert.equal(fs.existsSync(x.file),false)

    // Negative controls. Roll back the authority as well as the desk, or
    // give both operators independent tables for the same synthetic job.
    const y = fresh(), old = fs.readFileSync(y.file)
    assert.deepEqual(attempt(y.file,y.initial,'north',()=>cut).result,released('A',8000000))
    fs.writeFileSync(y.file,old)
    assert.deepEqual(attempt(y.file,y.initial,'south',()=>cut).result,released('A',8000000))
    const make = shift.create()
    for (const team of ['north','south']){
      const separate = make()
      separate.assign(2)
      assert.deepEqual(separate.depart(team,separate.prepare(team),shift.snapshot(cut)),released('A',8000000))
    }
    const result = exercise()
    assert.deepEqual(result.rows.map(row=>row.released),[1,1,0,1,1,0])
    assert.match(report(result),/8,864001 s/)
    for (const value of [null,[],{fee:1},{first:'east'},{atUs:cut+0.5},{rollback:1},{deadlineUs:-1}])
      assert.throws(()=>replay(value),RangeError)
    console.log({...windows(),raceReleases:1,lostReplyReleases:1,rolledBackBoth:2,independent:2})
  } finally {fs.rmSync(root,{recursive:true})}
}

if (process.argv[2]==='worker' && process.send) {
  process.once('message',({file,initial,team,drop})=>{
    const {result} = attempt(file,initial,team,()=>cut)
    if (!drop) process.send(result)
    process.disconnect()
  })
  process.send('ready')
} else verify().catch(err=>{console.error(err);process.exitCode=1})
