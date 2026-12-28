'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {DatabaseSync} = require('node:sqlite')
const {fork} = require('node:child_process')
const {once} = require('node:events')
const {preparePair,pairDesk,act} = require('./freiburg-cutoff')
const {trial,exercise,report} = require('./freiburg-supervisors')
const t = 4244000
const setup = root=>preparePair(fs.mkdtempSync(path.join(root,'books-')),
  {deadlineUs:8000000,withdrawUs:null,reserveUs:null})
const ledger = pair=>path.join(pair.job[0],'gate.db')

function permutations(s) {
  return s?[...s].flatMap(a=>permutations(s.replace(a,'')).map(rest=>a+rest)):['']
}

function examples(root) {
  const cases = [[8000000,null,null,'released'],[7999999,null,null,'deadline'],
    [9000000,t,t+1,'unsupported']]
  for (const order of permutations('ACXY')) {
    for (const [deadline,w,r,outcome] of cases) {
      const row = trial(deadline,w,r,t,order,root)
      const stop = Math.min(order.indexOf('X'),order.indexOf('Y'))
      const c = order.indexOf('C'), a = order.indexOf('A')
      assert.equal(row.approved,a<stop)
      const claim = c>stop?'cancelled':c<a?'unregistered':outcome
      const late = claim==='released'
      assert.equal(row.claim,claim)
      assert.equal(row.final,late?'spent':'cancelled')
      assert.equal(row.decision,late?'too-late':'cancelled')
      for (const name of 'XY') assert.equal(row[name],order[stop]===name?row.decision:'conflict')
      assert.equal(row.missing,'unknown')
      assert.equal(row.altered,'unknown')
    }
  }
  assert.match(report(exercise(root)),/X zu spät · Y anderer Beleg/)
  for (const order of ['ACX','ACXX','XACYY',null,[]])
    assert.throws(()=>trial(8000000,null,null,t,order,root),RangeError)
}

function gaps(root,registered) {
  const pair = setup(root), other = setup(root)
  const [x,y] = pair.tickets
  const desk = pairDesk(pair)
  if (registered) desk.register()
  const before = fs.readFileSync(ledger(pair))
  for (const id of [null,undefined,x+' ',other.tickets[0]]) {
    assert.equal(desk.recover(id),'unknown')
    assert.throws(()=>desk.submit(id),RangeError)
  }
  assert.throws(()=>act(pair.job,'X'),RangeError)
  assert.equal(desk.recover(x),'unknown')
  assert.deepEqual(fs.readFileSync(ledger(pair)),before)
  assert.equal(desk.submit(x),'cancelled')
  const after = fs.readFileSync(ledger(pair))
  // Conflict can be known even when Y never attempted a submission.
  assert.equal(desk.recover(y),'conflict')
  assert.equal(desk.recover(x),'cancelled')
  assert.equal(desk.submit(y),'conflict')
  assert.equal(desk.submit(x),'cancelled')
  assert.equal(pairDesk({...other,tickets:pair.tickets}).recover(x),'unknown')
  assert.deepEqual(fs.readFileSync(ledger(pair)),after)
  // Swap the winner at the gate only. The other book or slot disagrees.
  const db = new DatabaseSync(ledger(pair))
  try {
    assert.equal(db.prepare("UPDATE history SET receipt=replace(receipt,?,?) WHERE task='X'").run(x,y).changes,1)
  } finally {db.close()}
  for (const id of [x,y]) {
    assert.equal(desk.recover(id),'unknown')
    assert.throws(()=>desk.submit(id))
  }
}

async function race(root,registered) {
  const pair = setup(root)
  const desk = pairDesk(pair)
  if (registered) {
    desk.register()
    assert.equal(desk.claim(()=>t),'released')
  }
  const workers = [...pair.tickets,...pair.tickets].map(id=>{
    const child = fork(__filename,['worker'],{silent:true})
    return {child,id,ready:once(child,'message'),done:once(child,'exit')}
  })
  try {
    await Promise.all(workers.map(w=>w.ready))
    for (const {child,id} of workers) child.send({pair,id})
    for (const {done} of workers) assert.deepEqual(await done,[0,null])
    assert.deepEqual(pair.tickets.map(id=>desk.recover(id)).sort(),
      [registered?'too-late':'cancelled','conflict'].sort())
    const db = new DatabaseSync(ledger(pair),{readOnly:true})
    try {assert.equal(db.prepare("SELECT count(*) n FROM history WHERE task='X'").get().n,1)}
    finally {db.close()}
  } finally {for (const {child} of workers) if (child.exitCode===null) child.kill()}
}

async function check() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(),'atlas-stop-test-'))
  try {
    examples(root)
    for (const registered of [false,true]) {
      gaps(root,registered)
      await race(root,registered)
    }
    console.log('72 histories, missing and crossed papers, changed records and two four-process races OK')
  } finally {fs.rmSync(root,{recursive:true})}
}

if (process.argv[2]==='worker' && process.send) {
  process.once('message',({pair,id})=>{
    pairDesk(pair).submit(id)
    process.disconnect()
  })
  process.send('ready')
} else check().catch(err=>{console.error(err);process.exitCode=1})
