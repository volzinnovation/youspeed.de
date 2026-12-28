'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {spawnSync} = require('node:child_process')
const {DatabaseSync} = require('node:sqlite')
const {attempt} = require('./freiburg-restart')
const {recover} = require('./freiburg-readback')
const {setup,inspect,matrix,report} = require('./freiburg-receipt')

const missing = {state:'unknown',outcomes:null}
const open = {state:'open',outcomes:[null,null]}
const result = (a,b=null)=>({state:[a,b].includes('released')?'spent':'open',outcomes:[a,b]})
const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-driver-'))
const fresh = ()=>setup(fs.mkdtempSync(path.join(root,'case-')))
const cut = 4244000
const never = ()=>assert.fail('Unauthorized new observation')
function sql(file,cmd) {
  const db = new DatabaseSync(file)
  try {db.exec(cmd)} finally {db.close()}
}

try {
  const data = matrix(root)
  const expected = [result('unsupported'),result('released'),result('deadline'),result('deadline'),
    result('unsupported','released'),result('unsupported','deadline'),result('unsupported','released')]
  assert.deepEqual(data.times,[[4099999],[cut],[cut+1],[cut+2],
    [4099999,cut],[4099999,cut+1],[4099998,cut]])
  for (const [i,row] of data.checks.entries()) {
    assert.deepEqual(row,expected.map((x,j)=>i===j?x:missing))
    assert.deepEqual(data.weak[i],expected.map((_,j)=>(i<4)===(j<4)))
  }
  assert.deepEqual(data.missing,missing)
  assert.deepEqual(data.joint,open)
  assert.deepEqual(data.twin,missing)
  assert.match(report(data),/25 von 49/)

  const {file,driver,initial} = fresh()
  const other = fresh()
  const pre = [file,driver].map(p=>fs.readFileSync(p))
  const oldDriver = path.join(root,'old.db')
  fs.copyFileSync(driver,oldDriver)
  assert.deepEqual(inspect(file,other.driver,initial),missing)
  assert.deepEqual(inspect(file,driver,other.initial),missing)
  assert.throws(()=>attempt(file,initial,'north',never),RangeError)
  assert.throws(()=>recover(file,initial),RangeError)
  assert.throws(()=>attempt(file,initial,'north',never,other.driver),RangeError)
  const vanished = path.join(root,'absent.db')
  assert.throws(()=>attempt(file,initial,'north',never,vanished),{code:'ENOENT'})
  assert.equal(fs.existsSync(vanished),false)

  // A failure in the second file must roll back a decision in the first.
  sql(driver,"CREATE TRIGGER fault AFTER UPDATE ON receipt BEGIN SELECT RAISE(FAIL,'lost'); END")
  assert.throws(()=>attempt(file,initial,'north',()=>cut,driver),/lost/)
  sql(driver,'DROP TRIGGER fault')
  assert.deepEqual(inspect(file,driver,initial),open)
  const lost = spawnSync(process.execPath,['-e',
    "const [file,driver,initial]=process.argv.slice(1);"+
    "require('./freiburg-restart').attempt(file,initial,'north',()=>4244000,driver);process.exit(0)",
    file,driver,initial],{cwd:__dirname,encoding:'utf8'})
  assert.equal(lost.status,0,lost.stderr)
  assert.equal(lost.stdout,'')
  const post = [file,driver].map(p=>fs.readFileSync(p))
  assert.deepEqual(inspect(file,oldDriver,initial),missing)
  assert.throws(()=>attempt(file,initial,'south',never,oldDriver),RangeError)
  const query = spawnSync(process.execPath,['--permission','--allow-fs-read=.','--allow-fs-read='+root,
    'freiburg-receipt.js','--lesen',file,driver],{cwd:__dirname,encoding:'utf8',input:initial})
  assert.equal(query.status,0,query.stderr)
  assert.deepEqual(JSON.parse(query.stdout),result('released'))
  assert.equal(attempt(file,initial,'south',never,driver).result.reason,'spent')
  assert.deepEqual([file,driver].map(p=>fs.readFileSync(p)),post)

  // Roll back only the main file. No fresh release even if the sheet matches.
  fs.writeFileSync(file,pre[0])
  assert.deepEqual(inspect(file,driver,initial),missing)
  assert.throws(()=>attempt(file,initial,'north',never,driver),RangeError)
  // Joint rollback loses the independent evidence too.
  fs.writeFileSync(driver,pre[1])
  assert.deepEqual(inspect(file,driver,initial),open)
  assert.equal(attempt(file,initial,'south',()=>cut,driver).result.reason,'released')
  assert.deepEqual(inspect(file,driver,initial),result(null,'released'))

  // Same retry and last decision. Only the earlier check changes.
  const retry = fresh()
  const first = attempt(retry.file,retry.initial,'north',()=>4099999,retry.driver)
  const second = attempt(retry.file,first.copy,'south',()=>{
    assert.deepEqual(inspect(retry.file,retry.driver,first.copy),result('unsupported'))
    return cut
  },retry.driver)
  assert.deepEqual(inspect(retry.file,retry.driver,first.copy),result('unsupported','released'))
  sql(retry.file,'UPDATE log SET atUs=4099998 WHERE n=1')
  assert.deepEqual(inspect(retry.file,retry.driver,second.copy),missing)
  assert.throws(()=>attempt(retry.file,first.copy,'south',never,retry.driver),RangeError)
  console.log({pairs:49,sameSheets:25,matched:7,retainedReleases:1,jointRollbackReleases:2})
} finally {fs.rmSync(root,{recursive:true})}
