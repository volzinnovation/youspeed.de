'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {spawnSync} = require('node:child_process')
const {DatabaseSync} = require('node:sqlite')
const {preparePair,pairDesk,deliveryDesk} = require('./freiburg-cutoff')
const {checkpoint,compare,trial,exercise,report} = require('./freiburg-witness')
const t = 4244000
const setup = root=>preparePair(fs.mkdtempSync(path.join(root,'books-')),
  {deadlineUs:8000000,withdrawUs:null,reserveUs:null})

function permutations(s) {
  return s?[...s].flatMap(a=>permutations(s.replace(a,'')).map(rest=>a+rest)):['']
}

function histories(root) {
  for (const order of permutations('ACXY')) {
    for (const [deadlineUs,withdrawUs,reserveUs] of [[8000000,null,null],[7999999,null,null],[9000000,t,t+1]]) {
      const row = trial(deadlineUs,withdrawUs,reserveUs,t,order,root)
      const late = order.startsWith('AC') && deadlineUs===8000000
      assert.deepEqual(row,{deadlineUs,withdrawUs,reserveUs,start:t,order,
        decision:late?'too-late':'cancelled',before:'unconfirmed',after:'confirmed',
        rolledBack:'disputed',damaged:'unknown',wrong:'unknown',restored:'confirmed',
        stale:'advanced',erased:'disputed',missing:'unknown'})
    }
  }
  for (const bad of [null,'ACXYX','ACX','ACYZ',[]])
    assert.throws(()=>trial(8000000,null,null,t,bad,root),RangeError)
  const data = exercise(root)
  assert.match(report(data),/ACXY · erster Stopp zu spät · zweiter Eingang offen → belegt/)
  assert.doesNotMatch(JSON.stringify(data),/approval|request|checksum|\.db|[0-9a-f]{12}/)
  assert.deepEqual(fs.readdirSync(root),[])
}

function image({job:[folder]}) {
  return fs.readdirSync(folder,{recursive:true}).sort().map(name=>{
    const file = path.join(folder,name)
    return [name,fs.statSync(file).isFile()?fs.readFileSync(file):null]
  })
}

function lost(root) {
  const pair = setup(root)
  const desk = deliveryDesk(pair)
  const [x,y] = pair.tickets
  const empty = image(pair)
  assert.equal(checkpoint(pair,y),null)
  assert.deepEqual(image(pair),empty)
  desk.register()
  desk.submit(x)
  assert.equal(pairDesk(pair).submit(y),'conflict')
  const prior = image(pair)
  const early = checkpoint(pair,y)
  assert.equal(checkpoint(pair,x),null)
  assert.equal(checkpoint(pair,y+' '),null)
  assert.equal(compare(pair,y,early),'unconfirmed')
  assert.deepEqual(image(pair),prior)

  const child = spawnSync(process.execPath,[__filename,'lost'],{input:JSON.stringify(pair)})
  assert.equal(child.status,42,String(child.stderr))
  assert.equal(child.stdout.length,0)
  const final = image(pair)
  const late = checkpoint(pair,y)
  assert.equal(compare(pair,y,early),'advanced')
  assert.equal(compare(pair,y,late),'confirmed')
  assert.equal(checkpoint(pair,y),late)
  assert.doesNotMatch(late,new RegExp(x+'|'+y+'|'+JSON.parse(pair.job[4]).id))
  const changed = JSON.parse(late)
  changed[3] = false
  for (const bad of [null,undefined,{},'[]',late.slice(0,-1),late+' ',late.repeat(5),JSON.stringify(changed)])
    assert.equal(compare(pair,y,bad),'unknown')
  const other = setup(root)
  for (const id of other.tickets) deliveryDesk(other).submit(id)
  assert.equal(compare(pair,y,checkpoint(other,other.tickets[1])),'unknown')
  for (const id of [x,y+' ',null,new String(y)]) assert.equal(compare(pair,id,late),'unknown')
  assert.deepEqual(image(pair),final)
}

function forked(root) {
  const pair = setup(root)
  const [x,y] = pair.tickets
  const desk = deliveryDesk(pair)
  desk.register()
  function fork(name) {
    const folder = path.join(root,name)
    fs.cpSync(pair.job[0],folder,{recursive:true})
    return {...pair,job:[folder,...pair.job.slice(1)]}
  }
  const cancelled = fork('cancelled'), twin = fork('twin'), reversed = fork('reversed')
  assert.equal(desk.claim(()=>t),'released')
  desk.submit(x)
  desk.submit(y)
  const saved = checkpoint(pair,y)
  // Both receipts can look valid in a different history under the exact
  // same permit. Even identical clock samples give distinct claim editions.
  assert.equal(deliveryDesk(twin).claim(()=>t),'released')
  for (const alternate of [cancelled,twin,reversed]) {
    const reader = deliveryDesk(alternate)
    const ids = alternate===reversed?[y,x]:[x,y]
    for (const id of ids) assert.equal(reader.submit(id).receipt,'recorded')
    assert.equal(compare(alternate,ids[1],checkpoint(alternate,ids[1])),'confirmed')
    assert.equal(compare(alternate,y,saved),'disputed')
  }
}

function corrupt(root) {
  for (const [book,sql] of [
    ['gate',"UPDATE history SET answer='cancelled' WHERE task='X'"],
    ['gate','UPDATE history SET receipt=receipt || char(0)'],
    ['gate','DELETE FROM second_stop'],
    ['gate','UPDATE second_stop SET approval=approval || char(0)'],
    ['authority','UPDATE cancellation SET id=id || char(0)'],
    ['authority','UPDATE editions SET edition=edition || char(0)'],
    ['driver','UPDATE receipt SET paper=paper || char(0)']
  ]) {
    const pair = setup(root)
    const [x,y] = pair.tickets
    const desk = deliveryDesk(pair)
    desk.register()
    assert.equal(desk.claim(()=>t),'released')
    desk.submit(x)
    desk.submit(y)
    const saved = checkpoint(pair,y)
    assert.equal(compare(pair,y,saved),'confirmed')
    const folder = book==='gate'?pair.job[0]:path.join(pair.job[0],'second',JSON.parse(pair.job[4]).id)
    const db = new DatabaseSync(path.join(folder,book+'.db'))
    try {db.exec(sql)} finally {db.close()}
    const damaged = image(pair)
    assert.equal(compare(pair,y,saved),'unknown',sql)
    assert.equal(checkpoint(pair,y),null,sql)
    assert.deepEqual(image(pair),damaged)
  }
}

if (process.argv[2]==='lost') {
  const pair = JSON.parse(fs.readFileSync(0,'utf8'))
  deliveryDesk(pair).submit(pair.tickets[1])
  process.exit(42)
} else {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-check-witness-'))
  try {
    histories(root)
    lost(root)
    forked(root)
    corrupt(root)
    console.log('72 histories, lost reply, read-only comparisons, three forks and seven damaged records OK')
  } finally {fs.rmSync(root,{recursive:true})}
}
