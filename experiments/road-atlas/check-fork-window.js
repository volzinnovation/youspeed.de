'use strict'
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const { join } = require('node:path')
const { roads } = require('./incident.js').loadStudy()
const fixture = require('./fork-window.json')
const review = require('./fork-window.js').createForkWindow()
const result = review(fixture)

// Independently trace both directed paths without a solver or route times.
const shared = [3595,6901,280,6949,6164,6163,224,9360,9361,4813,6369,4733,225,226,5276]
const via = [4740,5278,5257,3605,5256,1989,3349]
const around = [5772,883,4783,4784,8633,885,884,8634,890,8912,5265,5266]
const tail = [3350,9507,8370,42,39,43,4577]
function trace(middle) {
  let node=2644, us=540e6, dm=0, fork, bridge
  for (const [i,id] of [...shared,...middle,...tail].entries()) {
    const [a,b,way,,,forward,backward,tags,meters] = roads.edges[id]
    assert.ok(a===node || b===node)
    if (i===shared.length) fork=us
    if (way===4818690) { assert.equal(bridge,undefined); bridge=us }
    let speed = a===node?forward:backward
    assert.ok([30,50].includes(speed))
    if (Object.keys(tags).length) {
      assert.deepEqual(tags,{'maxspeed:conditional':'30 @ (22:00-06:00)'})
      speed=30
    }
    dm+=meters*10
    us+=meters*10*360000/speed
    if (i===6) us+=631200
    assert.ok(Number.isSafeInteger(us))
    node=a===node?b:a
  }
  assert.equal(node,5026)
  return {fork,bridge,dockUs:us+150e6,spare:4430500-(dm+800)*20-4000000}
}
const direct=trace(via), bypass=trace(around)
assert.equal(direct.fork,bypass.fork)
assert.equal(bypass.bridge,undefined)
assert.equal(result.paths.sharedSections,shared.length)
const {fork,bridge}=direct
assert.deepEqual([fork,bridge],[601766400,633640800])
const lastFork=fork+900e6-bypass.dockUs, lastBridge=bridge+900e6-direct.dockUs
assert.deepEqual([lastFork,lastBridge],[603420000,657640800])
assert.deepEqual([bypass.spare,direct.spare],[380,0])
assert.deepEqual(result.history.map(row=>row.road.state),
  ['unknown','unknown','closed','closed','closed','closed','open','open'])
const [,before,first,late,,,,after]=result.history
assert.equal(before.heldAtFork.slackUs,1)
assert.equal(first.heldAtFork.dockUs,900e6)
assert.equal(first.leftForkImmediately.forkPassed,true)
assert.equal(late.heldAtFork.reason,'late')
assert.equal(after.leftForkImmediately.heldAtBridge.slackUs,-1)

// Release exactly at the claimed bound, then one microsecond later.
// Compare unrounded energy as integer watt-microseconds.
let trials=0, fullForkWait=0, fullBridgeWait=0
for (let idleWatts=0;idleWatts<=3600;idleWatts++) {
  const input={...fixture,idleWatts,reopenedUs:610e6,openReceivedUs:620e6}
  const {paths}=review(input)
  for (const [name,control,arrival] of [['bypass',bypass,fork],['bridge',direct,bridge]]) {
    const {atUs,dockUs,atDockMilliWh,lastByTimeUs,lastWithinLimitsUs:end}=paths[name]
    assert.deepEqual([atUs,dockUs,atDockMilliWh],[arrival,control.dockUs,control.spare+4000000])
    assert.equal(lastByTimeUs,arrival+900e6-control.dockUs)
    if (end===lastFork) fullForkWait++
    if (end===lastBridge) fullBridgeWait++
    assert.ok(end>=arrival)
    const {history}=review({...input,queriesUs:[end,end+1]})
    for (const [i,row] of history.entries()) {
      const option=name==='bypass'?row.heldAtFork:row.leftForkImmediately.heldAtBridge
      const waited=row.asOfUs-arrival
      const draw=BigInt(idleWatts)*BigInt(waited)
      const within=waited+control.dockUs<=900e6 && draw<=BigInt(control.spare)*3600000n
      assert.equal(within,i===0)
      assert.equal(option.reason==='within-limits',within)
      assert.equal(option.atDockMilliWh,atDockMilliWh-Number((draw+3599999n)/3600000n))
      trials++
    }
  }
}
assert.deepEqual([trials,fullForkWait,fullBridgeWait],[14404,828,1])

// Remove all future evidence. Neither hypothetical history may change.
for (const row of result.history) {
  const input={...fixture,queriesUs:[row.asOfUs]}
  if (row.asOfUs<fixture.closedReceivedUs) input.closedReceivedUs=null
  if (row.asOfUs<fixture.openReceivedUs) input.reopenedUs=input.openReceivedUs=null
  assert.deepEqual(review(input).history,[row])
}
for (const delay of [-1,0,1]) {
  const notices={...fixture,closedReceivedUs:lastFork+delay,openReceivedUs:lastBridge+delay}
  const [a,b]=review({...notices,queriesUs:[lastFork,lastBridge]}).history
  assert.equal(a.road.state,delay>0?'unknown':'closed')
  assert.equal(b.leftForkImmediately.heldAtBridge.reason,delay>0?'opening-unconfirmed':'within-limits')
  const [c,d]=review({...notices,queriesUs:[lastFork+delay,lastBridge+delay]}).history
  assert.equal(c.road.state,'closed')
  assert.equal(c.heldAtFork.reason,delay>0?'late':'within-limits')
  assert.equal(d.road.state,'open')
  assert.equal(d.leftForkImmediately.heldAtBridge.reason,delay>0?'late':'within-limits')
}
const [early,unknown]=review({...fixture,closedReceivedUs:null,openReceivedUs:null,
  queriesUs:[600e6,lastBridge]}).history
assert.deepEqual(early.heldAtFork,{reason:'before-checkpoint'})
assert.equal(unknown.leftForkImmediately.heldAtBridge.reason,'opening-unconfirmed')
const [old,expired]=review({...fixture,closedReceivedUs:680e6,queriesUs:[680e6,900000001]}).history
assert.equal(old.road.state,'open')
assert.deepEqual(expired,{asOfUs:900000001,reason:'expired'})
for (const patch of [{extra:null},{synthetic:false},{closedReceivedUs:599e6},{reopenedUs:null},
    {openReceivedUs:656e6},{idleWatts:null},{idleWatts:0.5},{idleWatts:3601},
    {queriesUs:[]},{queriesUs:[fork,fork]},{queriesUs:[bridge,fork]},{queriesUs:[fork+0.1]}])
  assert.throws(()=>review({...fixture,...patch}),RangeError)
for (const args of [[],['--stdin']])
  assert.deepEqual(JSON.parse(execFileSync(process.execPath,[join(__dirname,'fork-window.js'),...args],
    {input:JSON.stringify(fixture),encoding:'utf8',timeout:15000})),result)
console.log({fork,bridge,lastFork,lastBridge,trials,fullForkWait,fullBridgeWait})
