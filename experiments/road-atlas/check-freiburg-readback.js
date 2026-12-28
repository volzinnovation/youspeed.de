'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {DatabaseSync} = require('node:sqlite')
const {spawnSync} = require('node:child_process')
const {setup,attempt} = require('./freiburg-restart')
const {recover,replay,exercise,report} = require('./freiburg-readback')
const cut = 4244000
const open = (last=null,stale=false)=>({state:'open',last,stale})
const spent = (stale=false)=>({state:'spent',last:'released',stale})
const missing = stale=>open('unsupported',stale)

const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-check-readback-'))
const fresh = (...args)=>setup(fs.mkdtempSync(path.join(root,'job-')),...args)
function execute(file,sql) {
  const db = new DatabaseSync(file)
  try {db.exec(sql)} finally {db.close()}
}

try {
  const example = exercise(root)
  assert.deepEqual(example.alternatives,[
    {current:missing(false),old:missing(true)},
    {current:spent(),old:spent(true)},
    {current:open('deadline'),old:open('deadline',true)}])
  assert.deepEqual(example.bothRewound,open())
  assert.deepEqual(example.withdrawn,[missing(false),missing(false)])
  assert.deepEqual(example.reserve,[missing(true),spent(true)])
  assert.match(report(example),/keine zweite Vergabe/)

  // A read during a write sees only the committed prefix. After commit,
  // both the old and new copies recover the release, never its route.
  const pending = fresh()
  const writer = new DatabaseSync(pending.file)
  try {
    writer.exec("BEGIN IMMEDIATE; INSERT INTO log VALUES(1,'north',4244000,'released')")
    assert.deepEqual(recover(pending.file,pending.initial),open())
    writer.exec('COMMIT')
    assert.deepEqual(recover(pending.file,pending.initial),spent(true))
  } finally {writer.close()}

  const {file,initial} = fresh()
  const pristine = fs.readFileSync(file)
  const lost = attempt(file,initial,'north',()=>{
    assert.deepEqual(recover(file,initial),open())
    return cut
  }).copy
  const after = fs.readFileSync(file)
  // New process with read permission only and no in-memory claim.
  const readOnly = input=>spawnSync(process.execPath,['--permission','--allow-fs-read=.',
    '--allow-fs-read='+root,'freiburg-readback.js','--lesen',file],{cwd:__dirname,encoding:'utf8',input})
  const reply = readOnly(initial)
  assert.equal(reply.status,0,reply.stderr)
  assert.deepEqual(JSON.parse(reply.stdout),spent(true))
  const refused = readOnly(initial+' ')
  assert.equal(refused.status,1)
  assert.equal(refused.stdout,'')
  assert.match(refused.stderr,/Keine verlässliche Auskunft/)
  for (let i=0;i<3;i++) {
    assert.deepEqual(recover(file,initial),spent(true))
    assert.deepEqual(recover(file,lost),spent())
  }
  assert.deepEqual(fs.readFileSync(file),after)
  assert.deepEqual(fs.readdirSync(path.dirname(file)),['authority.db'])
  const later = attempt(file,initial,'south',()=>assert.fail('Spent job checked again'))
  assert.equal(later.result.reason,'spent')
  assert.deepEqual(recover(file,later.copy),spent())
  assert.deepEqual(fs.readFileSync(file),after)

  // Retaining the fuller desk copy can detect a rewind. Losing both
  // looks like a genuinely new register and permits a second claim.
  fs.writeFileSync(file,pristine)
  assert.throws(()=>recover(file,lost),RangeError)
  assert.deepEqual(recover(file,initial),open())
  assert.equal(attempt(file,initial,'south',()=>cut).result.reason,'released')
  assert.throws(()=>recover(file,lost),RangeError)
  for (const copy of [fresh().initial,initial+' ',initial.replace('8000000','9000000'),
    initial.replace('"driver":2','"driver":1'),null]) assert.throws(()=>recover(file,copy),RangeError)
  const vanished = path.join(root,'absent.db')
  assert.throws(()=>recover(vanished,initial),{code:'ENOENT'})
  assert.equal(fs.existsSync(vanished),false)

  // Even well-formed SQLite rows can contradict the model schedule.
  for (const sql of [
    "UPDATE log SET reason='deadline'",
    'UPDATE log SET atUs=4244001',
    'UPDATE job SET withdrawUs=4244000',
    'UPDATE log SET n=2',
    "INSERT INTO log VALUES(2,'south',4244001,'deadline')"
  ]) {
    fs.writeFileSync(file,after)
    execute(file,sql)
    assert.throws(()=>recover(file,lost),RangeError)
  }

  // On withdrawal, the first nonempty prefix still conceals a later
  // switch to B. The last supporting start is inclusive.
  const alt = fresh(9000000,cut,cut+1)
  const earlier = attempt(alt.file,alt.initial,'south',()=>cut).copy
  assert.deepEqual(recover(alt.file,earlier),missing(false))
  const latest = attempt(alt.file,earlier,'north',()=>4380000).copy
  assert.deepEqual(recover(alt.file,earlier),spent(true))
  assert.deepEqual(recover(alt.file,latest),spent())

  let cases = 0
  for (const first of ['north','south']) for (const lost of [false,true])
    for (const rollback of [false,true]) for (const [options,left,right] of [
      [{},spent,spent],
      [{atUs:3899999},spent,spent],
      [{atUs:3900000,secondUs:4099999},missing,missing],
      [{atUs:4000000,secondUs:4100000},missing,spent],
      [{atUs:4099999,secondUs:cut+1},missing,s=>open('deadline',s)],
      [{atUs:cut+1,secondUs:cut},s=>open('deadline',s),s=>open('stale',s)],
      [{withdrawUs:cut,reserveUs:cut+1,deadlineUs:8864000},missing,s=>open('deadline',s)],
      [{withdrawUs:cut,reserveUs:cut+1,deadlineUs:8864001},missing,spent],
      [{withdrawUs:cut,reserveUs:cut+1,deadlineUs:9000000,secondUs:4380001},missing,missing]
    ]) {
      assert.deepEqual(replay({...options,first,lost,rollback},root),
        {synthetic:true,checks:[left(rollback),right(rollback)]})
      cases++
    }
  for (const invalid of [{deadlineUs:-1},{atUs:cut+0.1},{fee:1},{first:'east'},null])
    assert.throws(()=>replay(invalid,root),RangeError)
  console.log({cases,equalSheets:3,unexpectedWrites:0,rewoundReleases:2})
} finally {fs.rmSync(root,{recursive:true})}
