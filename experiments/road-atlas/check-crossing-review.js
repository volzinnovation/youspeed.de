'use strict'
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const { join } = require('node:path')
const { roads } = require('./incident.js').loadStudy()
const { evidenceAt } = require('./incident-timing.js')
const fixture = require('./crossing-review.json')
const review = require('./crossing-review.js').createCrossingReview()
const result = review(fixture)

// Independently trace the shared approach, including the pause after seven
// sections. Read directed speeds and distances from the pinned graph only.
const ids = [3595,6901,280,6949,6164,6163,224,9360,9361,4813,6369,4733,225,226,
  5276,4740,5278,5257,3605,5256,1989]
let node=2644, clock=564e6, enterUs
for (const [i,id] of ids.entries()) {
  const [a,b,way,,,forward,backward,tags,meters] = roads.edges[id]
  assert.ok(a===node || b===node)
  let speed = a===node?forward:backward
  assert.ok([30,50].includes(speed))
  if (Object.keys(tags).length) {
    assert.deepEqual(tags,{'maxspeed:conditional':'30 @ (22:00-06:00)'})
    speed=30
  }
  if (way===4818690) {
    assert.equal(i,20)
    enterUs=clock
  }
  clock+=meters*10*360000/speed
  assert.ok(Number.isSafeInteger(clock))
  if (i===6) clock+=631200
  node=a===node?b:a
}
const exitUs=clock
assert.equal(node,2713)
assert.deepEqual(result.crossing,{way:4818690,section:1989,resumeUs:580982400,
  enterUs,exitUs,originalIssueUs:570e6,originalReceiptUs:570e6})
assert.deepEqual([enterUs,exitUs],[657640800,659628000])
assert.deepEqual(result.history.map(h=>h.reason),['before-exit','awaiting-road','awaiting-road',
  'recorded-closure','recorded-closure','expired-road'])
assert.deepEqual(result.history[2].spans.map(s=>s.state),['open','missing','open'])
assert.deepEqual(result.history[2].spans[1].firstReceiptUs,{open:null,closed:null})
assert.deepEqual(result.history[3].spans[1].firstReceiptUs,{open:null,closed:700e6})
assert.equal(result.history[3].closedUs,1e6)
assert.equal(result.history[4].closedUs,1e6)
assert.deepEqual(result.history.at(-1),{asOfUs:900000001,reason:'expired-road'})
// At 700 the current road snapshot correctly says open. It cannot certify
// the whole earlier crossing, which intersects the delayed closure.
const snapshot = evidenceAt({schedule:fixture.scheduleUs.map(t=>t/1e6),
  messages:fixture.messages.map(m=>({source:'road',issued:m.issuedUs/1e6,
    received:m.receivedUs/1e6,value:m.value}))},700)
assert.equal(snapshot.road.value,'open')
assert.equal(snapshot.road.issued,660)
for (const row of result.history) {
  const messages = fixture.messages.filter(m=>m.receivedUs<=row.asOfUs)
  const replay = review({...fixture,messages,queriesUs:[row.asOfUs]})
  assert.deepEqual(replay.history,[row])
}
const reversed = [...fixture.messages,...fixture.messages,
  {...fixture.messages[1],receivedUs:810e6}].reverse()
assert.deepEqual(review({...fixture,messages:reversed}),result)
const late = review({...fixture,messages:[...reversed,
  {issuedUs:658e6,receivedUs:700000001,value:'open'}]})
assert.deepEqual(late.history.slice(0,4),result.history.slice(0,4))
assert.equal(late.history[4].reason,'conflicting-road')
assert.deepEqual(late.history[4].spans[1].firstReceiptUs,{open:700000001,closed:700e6})
assert.ok(!('closedUs' in late.history[4]))
const base = review({...fixture,scheduleUs:[],messages:[]}).history[3]
assert.equal(base.closedUs,0)
assert.deepEqual(base.spans,[{issuedUs:570e6,fromUs:enterUs,untilUs:exitUs,state:'open',
  firstReceiptUs:{open:570e6,closed:null}}])

// Five independent spans, including a single microsecond at either end.
// Outside closures end at entry and start exactly at exit.
const scheduleUs = [enterUs-1,enterUs,enterUs+1,658e6,659e6,exitUs-1,exitUs]
const lengths = [1,359199,1000000,627999,1]
const totals = {'conflicting-road':0,'awaiting-road':0,'recorded-closure':0,'no-recorded-closure':0}
for (let mask=0;mask<1024;mask++) {
  const states = lengths.map((_,i)=>['open','closed','missing','conflict'][(mask>>(2*i))&3])
  const messages = []
  for (const [i,state] of ['closed',...states,'closed'].entries()) {
    const issuedUs = scheduleUs[i]
    for (const value of ['open','closed']) if (state==='conflict' || state===value)
      messages.push({issuedUs,receivedUs:issuedUs,value})
  }
  const [row] = review({...fixture,scheduleUs,messages,queriesUs:[exitUs]}).history
  assert.deepEqual(row.spans.map(s=>s.state),states)
  assert.deepEqual(row.spans.map(s=>s.untilUs-s.fromUs),lengths)
  const reason = states.includes('conflict')?'conflicting-road':states.includes('missing')?
    'awaiting-road':states.includes('closed')?'recorded-closure':'no-recorded-closure'
  assert.equal(row.reason,reason)
  totals[reason]++
  if (reason==='conflicting-road' || reason==='awaiting-road') assert.ok(!('closedUs' in row))
  else assert.equal(row.closedUs,lengths.reduce((n,len,i)=>n+(states[i]==='closed'?len:0),0))
}
assert.deepEqual(totals,{'conflicting-road':781,'awaiting-road':211,'recorded-closure':31,
  'no-recorded-closure':1})
for (const patch of [{synthetic:false},{extra:true},{scheduleUs:[580982400]},{queriesUs:[]},
    {queriesUs:[660e6,660e6]},{queriesUs:[660e6+0.5]},{queriesUs:[900e6,700e6]}])
  assert.throws(()=>review({...fixture,...patch}),RangeError)
for (const patch of [{issuedUs:651e6},{value:'unknown'},{receivedUs:656e6},{other:'open'}])
  assert.throws(()=>review({...fixture,messages:[{...fixture.messages[0],...patch}]}),RangeError)
for (const args of [[],['--stdin']])
  assert.deepEqual(JSON.parse(execFileSync(process.execPath,[join(__dirname,'crossing-review.js'),...args],
    {input:JSON.stringify(fixture),encoding:'utf8',timeout:15000})),result)
console.log({enterUs,exitUs,totals})
