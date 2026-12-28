'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {DatabaseSync} = require('node:sqlite')
const {fork,spawnSync} = require('node:child_process')
const {once} = require('node:events')
const {setup,review,cancel,retry,inspect} = require('./freiburg-receipt')
const {attempt} = require('./freiburg-restart')
const {approve,reissue,reopen,claim} = require('./freiburg-reissue')
const {exercise,report} = require('./freiburg-terms')
const cut = 4244000
const alternate = {deadlineUs:9000000,withdrawUs:cut,reserveUs:cut+1}
const args = ({file,driver,initial})=>[file,driver,initial]
const bytes = ({file,driver})=>[fs.readFileSync(file),fs.readFileSync(driver)]
const never = ()=>assert.fail('The clock should never be read')

function prepare(root,t=4000000) {
  const folder = fs.mkdtempSync(path.join(root,'case-'))
  const first = setup(folder)
  attempt(first.file,first.initial,'north',()=>t,first.driver)
  const request = review(...args(first))
  const input = [folder,first.initial,request]
  assert.throws(()=>approve(...input,alternate),RangeError)
  cancel(...args(first),request)
  return {folder,first,request,input}
}

// Use the measured section lengths and speeds directly. Both additional
// events take effect at issue. B's evidence covers arrival through 9 s.
const {edges} = require('./check-holdouts').snapshot('freiburg')
const cost = i=>edges[i][8]*3600000/edges[i][5]
const a = cost(432), b = cost(263)+cost(694)
assert.deepEqual([a,b],[3756000,4620000])
function decision({deadlineUs,withdrawUs,reserveUs},t) {
  assert.ok(t>=4100000)
  const options = []
  if (withdrawUs===null || withdrawUs>t) options.push(['A',a])
  if (reserveUs!==null && reserveUs<=t && t+b<=9000000) options.push(['B',b])
  const best = options.sort((x,y)=>x[1]-y[1])[0]
  if (!best || t+best[1]>deadlineUs)
    return {reason:best?'deadline':'unsupported',selected:null,finishUs:null}
  return {reason:'released',selected:best[0],finishUs:t+best[1]}
}

function matrix(root) {
  const result = exercise(root)
  assert.deepEqual(fs.readdirSync(root),[])
  assert.equal(result.synthetic,true)
  assert.match(result.attribution,/OpenStreetMap contributors/)
  assert.match(report(result),/Süd 4,244001 vergeben/)
  assert.equal(result.rows.length,10)
  assert.deepEqual(result.rows.map(r=>r.state==='spent'),[true,false,true,false,true,true,true,false,true,true])
  for (const [i,row] of result.rows.entries()) {
    const t = i===9?4380000:cut
    const one = decision(row,t).reason
    assert.deepEqual(row.attempts,one==='released'?[t]:[t,t+1])
    assert.deepEqual(row.outcomes,row.attempts.map(t=>decision(row,t).reason))
    assert.equal(row.state,row.outcomes.includes('released')?'spent':'open')
  }
}

function grid(root) {
  let tested = 0
  function run(terms,t) {
    const {input,folder,first,request} = prepare(root)
    const full = [...input,terms,approve(...input,terms)]
    const next = reissue(...full)
    const expected = {state:'open',outcomes:[null,null]}
    for (const [i,team] of ['north','south'].entries()) {
      const prediction = decision(terms,t+i)
      const {result} = claim(...full,team,()=>t+i)
      assert.deepEqual(result,prediction)
      expected.outcomes[i] = prediction.reason
      if (prediction.reason==='released') expected.state = 'spent'
      assert.deepEqual(inspect(...args(reopen(...full))),expected)
      if (expected.state==='spent') break
    }
    assert.equal(retry(...args(first),request),'cancelled')
    assert.equal(retry(...args(next),request),'stale')
    assert.equal(claim(...full,'south',never).result.reason,expected.state==='spent'?'spent':'invalid')
    fs.rmSync(folder,{recursive:true})
    tested++
  }
  const clocks = [null,cut-1,cut,cut+1]
  for (const deadlineUs of [7999999,8000000,8000001,8863999,8864000,8864001,9000000])
    for (const withdrawUs of clocks) for (const reserveUs of clocks)
      run({deadlineUs,withdrawUs,reserveUs},cut)
  for (const t of [4379999,4380000,4380001]) run(alternate,t)
  return tested
}

function crossings(root) {
  const p = prepare(root), other = prepare(root), spent = prepare(root,cut)
  const slip = approve(...p.input,alternate)
  const second = approve(...p.input,alternate)
  const foreign = approve(...other.input,alternate)
  const full = [...p.input,alternate,slip]
  const marker = path.join(p.folder,'successor')
  assert.throws(()=>approve(...spent.input,alternate),RangeError)
  assert.equal(reissue(...spent.input,alternate,slip),null)
  assert.equal(fs.existsSync(path.join(spent.folder,'successor')),false)
  const invalid = [null,[],{},Object.create(alternate),{...alternate,extra:0},
    {...alternate,deadlineUs:'9000000'},{...alternate,deadlineUs:-0},
    {...alternate,withdrawUs:4000000},{...alternate,reserveUs:9000001},
    {...alternate,withdrawUs:false},{...alternate,reserveUs:undefined},
    {...alternate,get deadlineUs(){return 9000000}}]
  for (const options of invalid) {
    assert.throws(()=>approve(...p.input,options),RangeError)
    assert.throws(()=>reissue(...p.input,options,slip),RangeError)
  }
  for (const key of Object.keys(alternate)) {
    const changed = {...alternate,[key]:alternate[key]-1}
    const altered = JSON.stringify({...JSON.parse(slip),terms:changed})
    assert.throws(()=>reissue(...p.input,changed,slip),RangeError)
    assert.throws(()=>reissue(...p.input,changed,altered),RangeError)
  }
  for (const bad of [null,foreign,p.request,slip+' ','{','{}','x'.repeat(513)])
    assert.throws(()=>reissue(...p.input,alternate,bad),RangeError)
  assert.throws(()=>reissue(...p.input,alternate),RangeError)
  assert.equal(fs.existsSync(marker),false)
  const next = reissue(...full)
  const prior = bytes(next)
  const saved = fs.readFileSync(marker)
  assert.throws(()=>reissue(...p.input),{code:'EEXIST'})
  assert.throws(()=>reissue(...p.input,alternate,second),{code:'EEXIST'})
  assert.throws(()=>reopen(...p.input),RangeError)
  assert.throws(()=>claim(...p.input,alternate,second,'north',never),RangeError)
  fs.writeFileSync(marker,JSON.stringify({...JSON.parse(saved),approval:second}))
  assert.throws(()=>reopen(...full),RangeError)
  assert.throws(()=>reopen(...p.input,alternate,second),{code:'ENOENT'})
  fs.writeFileSync(marker,saved)
  assert.deepEqual(bytes(next),prior)
  const old = reissue(...other.input)
  assert.throws(()=>reopen(...other.input,alternate,foreign),RangeError)
  assert.throws(()=>reissue(...other.input,alternate,foreign),{code:'EEXIST'})
  assert.deepEqual(reopen(...other.input),old)

  // The old sheet and both successor records still match each other
  // after these coordinated edits. Only the operator's terms expose them.
  for (const key of ['withdrawUs','reserveUs']) {
    const db = new DatabaseSync(next.file), book = new DatabaseSync(next.driver)
    try {
      db.prepare('UPDATE job SET '+key+'=NULL').run()
      const doc = JSON.parse(book.prepare('SELECT paper FROM receipt').get().paper)
      doc.job[key] = null
      book.prepare('UPDATE receipt SET paper=?').run(JSON.stringify(doc))
    } finally {db.close();book.close()}
    assert.equal(inspect(...args(next)).state,'open')
    assert.equal(inspect(...args(next),alternate).state,'unknown')
    assert.throws(()=>reopen(...full),RangeError)
    assert.throws(()=>attempt(next.file,next.initial,'north',never,next.driver,alternate),RangeError)
    fs.writeFileSync(next.file,prior[0])
    fs.writeFileSync(next.driver,prior[1])
  }
  assert.deepEqual(reopen(...full),next)
}

function restart(root) {
  const {input} = prepare(root)
  const full = [...input,alternate,approve(...input,alternate)]
  const next = reissue(...full)
  const child = spawnSync(process.execPath,['-e',`
    const params = JSON.parse(require('node:fs').readFileSync(0,'utf8'))
    require('./freiburg-reissue').claim(...params,'north',()=>4244000)
  `],{cwd:__dirname,encoding:'utf8',input:JSON.stringify(full)})
  assert.equal(child.status,0,child.stderr)
  assert.equal(child.stdout,'')
  assert.deepEqual(inspect(...args(reopen(...full))),{state:'open',outcomes:['unsupported',null]})
  assert.equal(claim(...full,'north',never).result.reason,'invalid')
  assert.deepEqual(claim(...full,'south',()=>cut+1).result,decision(alternate,cut+1))
  assert.equal(cancel(...args(next),review(...args(next))),'too-late')
  assert.equal(claim(...full,'north',never).result.reason,'spent')
}

function interrupted(root) {
  const {folder,input} = prepare(root)
  const full = [...input,alternate,approve(...input,alternate)]
  // The slot and directory are shared with the old procedure. Simulate
  // an interrupted installation before either new register is available.
  fs.mkdirSync(path.join(folder,'second'),{mode:0o700})
  assert.throws(()=>reissue(...full),{code:'EEXIST'})
  assert.equal(fs.statSync(path.join(folder,'successor')).size,0)
  assert.throws(()=>claim(...full,'north',never),RangeError)
  assert.throws(()=>reissue(...input),{code:'EEXIST'})
  assert.throws(()=>reissue(...full),{code:'EEXIST'})
}

async function race(root) {
  const {input} = prepare(root)
  const variants = [input,...[alternate,{...alternate,reserveUs:null}].map(terms=>
    [...input,terms,approve(...input,terms)])]
  const workers = variants.map(()=>{
    const proc = fork(__filename,['worker'],{stdio:['ignore','ignore','inherit','ipc']})
    return {proc,ready:once(proc,'message'),done:once(proc,'exit')}
  })
  await Promise.all(workers.map(w=>w.ready))
  workers.forEach(({proc},i)=>proc.send(variants[i]))
  const status = (await Promise.all(workers.map(w=>w.done))).map(([code])=>code)
  assert.deepEqual([...status].sort(),[0,2,2])
  const winner = status.indexOf(0)
  for (const [i,params] of variants.entries()) {
    if (i===winner) assert.equal(inspect(...args(reopen(...params)),params[3]).state,'open')
    else assert.throws(()=>reopen(...params),RangeError)
  }
}

async function check() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-check-terms-'))
  try {
    matrix(root)
    crossings(root)
    interrupted(root)
    restart(root)
    await race(root)
    console.log({histories:10,schedules:grid(root),crossedEvents:2,competingWriters:3,successors:1})
  } finally {fs.rmSync(root,{recursive:true})}
}

if (process.argv[2]==='worker' && process.send) {
  process.once('message',params=>{
    try {assert.ok(reissue(...params))} catch (e) {
      if (e.code!=='EEXIST') throw e
      process.exitCode = 2
    }
    process.disconnect()
  })
  process.send('ready')
} else check().catch(e=>{console.error(e);process.exitCode=1})
