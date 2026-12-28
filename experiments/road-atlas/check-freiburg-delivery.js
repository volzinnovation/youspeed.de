'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {fork,spawnSync} = require('node:child_process')
const {once} = require('node:events')
const {DatabaseSync} = require('node:sqlite')
const {preparePair,pairDesk,deliveryDesk} = require('./freiburg-cutoff')
const {trial,exercise,report} = require('./freiburg-delivery')
const t = 4244000
const setup = root=>preparePair(fs.mkdtempSync(path.join(root,'books-')),
  {deadlineUs:8000000,withdrawUs:null,reserveUs:null})
const ledger = pair=>path.join(pair.job[0],'gate.db')
const unknown = {answer:'unknown',receipt:'unknown'}
const pending = {answer:'conflict',receipt:'unconfirmed'}
const recorded = answer=>({answer,receipt:'recorded'})

function permutations(s) {
  return s?[...s].flatMap(a=>permutations(s.replace(a,'')).map(rest=>a+rest)):['']
}

function histories(root) {
  const cases = [[8000000,null,null,'released'],[7999999,null,null,'deadline'],
    [9000000,t,t+1,'unsupported']]
  for (const order of permutations('ACXY')) {
    const [a,c,x,y] = [...'ACXY'].map(task=>order.indexOf(task))
    for (const [deadline,w,r,outcome] of cases) {
      const row = trial(deadline,w,r,t,order,root)
      const claim = c>Math.min(x,y)?'cancelled':c<a?'unregistered':outcome
      const decision = claim==='released'?'too-late':'cancelled'
      assert.equal(row.approved,a<Math.min(x,y))
      assert.equal(row.claim,claim)
      assert.equal(row.X,x<y?decision:'conflict')
      assert.equal(row.Y,x>y?decision:'conflict')
      assert.deepEqual(row.first,recorded(decision))
      assert.deepEqual(row.before,pending)
      assert.deepEqual(row.after,recorded('conflict'))
      assert.deepEqual(row.retry,row.after)
    }
  }
  const data = exercise(root)
  assert.match(report(data),/Y zu spät · X anderer Beleg · Eingang vor Abgabe offen · danach belegt/)
  assert.doesNotMatch(JSON.stringify(data),/approval|request|checksum|\.db|[0-9a-f]{12}/)
  for (const bad of ['ACX','XYACX','AXXC',null,[]])
    assert.throws(()=>trial(8000000,null,null,t,bad,root),RangeError)
  assert.deepEqual(fs.readdirSync(root),[])
}

function legacy(root) {
  const pair = setup(root), crossed = setup(root)
  const [x,y] = pair.tickets
  const reader = deliveryDesk(pair), old = pairDesk(pair)
  const fresh = fs.readFileSync(ledger(pair))
  assert.deepEqual(reader.recover(y),{answer:'unrecorded',receipt:'unconfirmed'})
  for (const id of [null,undefined,x+' ',crossed.tickets[1]]) {
    assert.deepEqual(reader.recover(id),unknown)
    assert.throws(()=>reader.submit(id),RangeError)
  }
  assert.deepEqual(fs.readFileSync(ledger(pair)),fresh)
  assert.equal(old.submit(x),'cancelled')
  const prior = fs.readFileSync(ledger(pair))
  assert.equal(old.submit(y),'conflict')
  assert.deepEqual(reader.recover(x),recorded('cancelled'))
  assert.deepEqual(reader.recover(y),pending)
  assert.deepEqual(fs.readFileSync(ledger(pair)),prior)
  assert.deepEqual(reader.submit(y),recorded('conflict'))
  const after = fs.readFileSync(ledger(pair))
  assert.equal(old.recover(y),'conflict')
  assert.equal(old.submit(x),'cancelled')
  assert.deepEqual(reader.submit(y),recorded('conflict'))
  assert.deepEqual(deliveryDesk({...crossed,tickets:pair.tickets}).recover(y),unknown)
  assert.deepEqual(fs.readFileSync(ledger(pair)),after)
  // A gate copy from before Y erases the only evidence for Y, even
  // though the first decision still agrees with the occupied slot.
  fs.writeFileSync(ledger(pair),prior)
  assert.deepEqual(reader.recover(y),pending)
  assert.deepEqual(reader.recover(x),recorded('cancelled'))
  fs.writeFileSync(ledger(pair),after)
  assert.deepEqual(reader.recover(y),recorded('conflict'))
  const db = new DatabaseSync(ledger(pair))
  try {
    for (const column of ['approval','winner','other']) {
      db.exec('BEGIN IMMEDIATE')
      db.prepare('UPDATE second_stop SET '+column+'=?').run(crossed.tickets[0])
      db.exec('COMMIT')
      for (const id of [x,y]) {
        assert.deepEqual(reader.recover(id),unknown)
        assert.throws(()=>reader.submit(id),RangeError)
      }
      db.prepare('UPDATE second_stop SET approval=?,winner=?,other=?').run(pair.job[4],x,y)
    }
    db.exec('DELETE FROM second_stop')
    assert.deepEqual(reader.recover(y),unknown)
    assert.throws(()=>reader.submit(y),RangeError)
  } finally {db.close()}
}

function damaged(root) {
  for (const [table,columns] of [['permit',['paper']],['history',['task','answer','receipt']],
    ['second_stop',['approval','winner','other']]]) {
    for (const col of columns) {
      const pair = setup(root)
      const desk = deliveryDesk(pair)
      for (const id of pair.tickets) desk.submit(id)
      const db = new DatabaseSync(ledger(pair))
      try {db.exec(`UPDATE ${table} SET ${col}=${col} || char(0) || 'suffix'`)}
      finally {db.close()}
      for (const id of pair.tickets) {
        assert.deepEqual(desk.recover(id),unknown)
        assert.throws(()=>desk.submit(id),RangeError)
      }
    }
  }
}

function crash(root) {
  const pair = setup(root)
  const [x,y] = pair.tickets
  const run = (mode,id)=>{
    const child = spawnSync(process.execPath,[__filename,mode],{input:JSON.stringify({pair,id})})
    assert.equal(child.status,mode==='interrupt'?41:42,String(child.stderr))
  }
  const desk = deliveryDesk(pair)
  desk.register()
  assert.equal(desk.claim(()=>t),'released')
  run('lost',y)
  assert.deepEqual(desk.recover(y),recorded('too-late'))
  run('interrupt',x)
  // Let a writer recover a possible hot journal by replaying the winner.
  assert.deepEqual(desk.submit(y),recorded('too-late'))
  assert.deepEqual(desk.recover(x),pending)
  run('lost',x)
  assert.deepEqual(desk.recover(x),recorded('conflict'))
  assert.deepEqual(desk.recover(y),recorded('too-late'))
}

async function race(root,registered) {
  const pair = setup(root)
  const desk = deliveryDesk(pair)
  if (registered) desk.register()
  const workers = [...pair.tickets,...pair.tickets].map(id=>{
    const child = fork(__filename,['worker'],{silent:true})
    return {child,id,ready:once(child,'message'),done:once(child,'exit')}
  })
  try {
    await Promise.all(workers.map(w=>w.ready))
    for (const {child,id} of workers) child.send({pair,id})
    for (const {done} of workers) assert.deepEqual(await done,[0,null])
    const db = new DatabaseSync(ledger(pair),{readOnly:true})
    try {
      const rows = db.prepare('SELECT winner,other FROM second_stop').all()
      assert.equal(rows.length,1)
      const [{winner,other}] = rows
      assert.deepEqual([winner,other].sort(),[...pair.tickets].sort())
      assert.deepEqual(desk.recover(winner),recorded('cancelled'))
      assert.deepEqual(desk.recover(other),recorded('conflict'))
      assert.equal(db.prepare("SELECT count(*) n FROM history WHERE task='X'").get().n,1)
    } finally {db.close()}
  } finally {for (const {child} of workers) if (child.exitCode===null) child.kill()}
}

async function check() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-arrivals-'))
  try {
    legacy(root)
    damaged(root)
    crash(root)
    await race(root,false)
    await race(root,true)
    const clean = fs.mkdtempSync(path.join(root,'histories-'))
    histories(clean)
    console.log('72 histories, legacy conflicts, two lost replies, one interruption and two four-process races OK')
  } finally {fs.rmSync(root,{recursive:true})}
}

if (process.argv[2]==='worker' && process.send) {
  process.once('message',({pair,id})=>{
    assert.equal(deliveryDesk(pair).submit(id).receipt,'recorded')
    process.disconnect()
  })
  process.send('ready')
} else if (['lost','interrupt'].includes(process.argv[2])) {
  const {pair,id} = JSON.parse(fs.readFileSync(0,'utf8'))
  if (process.argv[2]==='interrupt') {
    // Terminate only this test process, after the insert and before COMMIT.
    const exec = DatabaseSync.prototype.exec
    let writing
    DatabaseSync.prototype.exec = function(sql) {
      if (sql.startsWith('CREATE TABLE second_stop')) writing = this
      if (writing===this && sql==='COMMIT') {
        assert.equal(this.prepare('SELECT other FROM second_stop').get().other,id)
        process.exit(41)
      }
      return exec.call(this,sql)
    }
  }
  deliveryDesk(pair).submit(id)
  process.exit(42)
} else check().catch(err=>{console.error(err);process.exitCode=1})
