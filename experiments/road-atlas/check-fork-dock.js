'use strict'
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const fixture = require('./fork-dock.json')
const review = require('./fork-dock.js').createDockReview()
const gap = (lostUs,restoredUs=null)=>({lostUs,restoredUs})
const base = review(fixture)
const earlier = structuredClone(fixture)
earlier.histories[1].restoredUs--
const single = review(earlier)
assert.equal(base.result,'no-common-release')
assert.deepEqual(base.common,{windows:[],count:0,witness:[0,1,2]})
assert.deepEqual(base.individual.map(h=>h.count),[201,201,200])
assert.equal(base.plan,null)
for (let drop=0;drop<3;drop++) {
  const pair=review({...fixture,histories:fixture.histories.filter((_,i)=>i!==drop)})
  assert.equal(pair.common.count,[100,100,101][drop])
}
assert.deepEqual(single.plan,{gateUs:605795899,extraHoldUs:199,dockUs:899999899})
assert.equal(single.common.count,1)
assert.equal(review(fixture).plan,null)

// Independent bypass walk. The committed approach crosses two more sections
// of 116 m and 82 m at 30 km/h. Each tick of extra hold shifts the original
// dock time. Test authorization directly at each of the 301 possible arrivals.
const departure=603419700
const gate=departure+(116+82)*360000/30
const dock=898346400+(departure-601766400)
const expiry=900000000
assert.equal(base.committedUs,departure)
assert.equal(base.firstGateUs,gate)
assert.equal(base.lastGateUs,gate+expiry-dock)
assert.equal(base.firstDockUs,dock)
assert.equal(base.remainingMilliWh,4000380)
const changes=[...fixture.histories,null,gap(dock-1,dock),
  gap(dock-2,dock+125),gap(dock+61,dock+188),gap(dock+125),gap(expiry),gap(expiry+1),gap(dock)]
const allowed=(h,t)=>!h || t<h.lostUs || (h.restoredUs!==null && t>=h.restoredUs)
const size=n=>n.toString(2).replaceAll('0','').length
const counts={'common-release':0,'unavoidable-refusal':0,'no-common-release':0}
let checks=0
for (let mask=1;mask<2**changes.length;mask++) {
  const histories=changes.filter((_,i)=>mask&(1<<i))
  const output=review({...fixture,histories})
  const ticks=[]
  const rejected=[]
  for (let wait=0;dock+wait<=expiry;wait++) {
    const bad=histories.reduce((bits,h,i)=>allowed(h,dock+wait)?bits:bits|(1<<i),0)
    if (!bad) ticks.push(gate+wait)
    rejected.push(bad)
    checks++
  }
  const {count,windows,witness}=output.common
  const projected=windows.flatMap(w=>Array.from({length:w.lastUs-w.firstUs+1},(_,i)=>w.firstUs+i))
  assert.deepEqual(projected,ticks)
  assert.equal(count,ticks.length)
  if (count) {
    assert.equal(output.result,'common-release')
    assert.deepEqual(witness,[])
    const wait=ticks[0]-gate
    assert.deepEqual(output.plan,{gateUs:ticks[0],dockUs:dock+wait,extraHoldUs:wait})
  } else {
    // Enumerate all subsets of the histories, without using interval cover.
    const blocks=set=>rejected.every(bad=>(bad&set)!==0)
    let minimum=histories.length
    for (let set=1;set<2**histories.length;set++)
      if (size(set)<minimum && blocks(set)) minimum=size(set)
    assert.equal(witness.length,minimum)
    assert.ok(blocks(witness.reduce((bits,i)=>bits|(1<<i),0)))
    assert.equal(output.plan,null)
    assert.equal(output.result,minimum===1?'unavoidable-refusal':'no-common-release')
  }
  counts[output.result]++
}

// No return to the fork. The other commitment has a different remaining
// drive time. Reacquiring evidence exactly at its last arrival still works.
const bridge=histories=>review({...fixture,branch:'bridge',histories})
const direct=bridge([null])
assert.equal(direct.firstGateUs,departure+31874400)
assert.equal(direct.firstDockUs,876000000+departure-601766400)
assert.equal(direct.remainingMilliWh,4000000)
assert.equal(direct.common.count,22346701)
assert.deepEqual(bridge([gap(700e6,expiry)]).plan,
  {gateUs:657640800,extraHoldUs:22346700,dockUs:expiry})
assert.equal(bridge([gap(700e6,expiry+1)]).result,'unavoidable-refusal')
assert.equal(bridge([gap(700e6)]).plan,null)
assert.equal(bridge([gap(700e6,direct.firstDockUs)]).common.count,direct.common.count)
assert.equal(bridge([gap(expiry)]).common.count,direct.common.count-1)
assert.equal(bridge([gap(expiry+1)]).common.count,direct.common.count)

for (const histories of [[],[undefined],Array(65).fill(null),Array(2),[gap(base.lastGateUs)],
  [gap(dock,dock)],[gap(dock,dock-1)],[gap(dock+0.5)],[gap('899999700')],
  [gap(dock,true)],[gap(dock,86400e6)],[{...gap(dock),retry:true}]])
  assert.throws(()=>review({...fixture,histories}),RangeError)
for (const patch of [{synthetic:false},{branch:'reverse'},{extra:true},{schema:null}])
  assert.throws(()=>review({...fixture,...patch}),RangeError)
assert.throws(()=>bridge([gap(base.lastGateUs+1)]),RangeError)
assert.equal(review({...fixture,histories:Array(64).fill(null)}).common.count,301)
const pieces=Array.from({length:64},(_,i)=>gap(dock+4*i,i===63?null:dock+4*i+4))
assert.deepEqual(review({...fixture,histories:pieces.reverse()}).common.witness,
  Array.from({length:64},(_,i)=>63-i))
const run=(...args)=>spawnSync(process.execPath,[require.resolve('./fork-dock.js'),...args],
  {input:JSON.stringify(earlier),encoding:'utf8',timeout:15000})
assert.deepEqual(JSON.parse(run().stdout),base)
assert.deepEqual(JSON.parse(run('--stdin').stdout),single)
assert.match(run('--bericht').stdout,/Keine Fahranweisung[\s\S]*199 µs/)
assert.equal(run('--unknown').status,2)
console.log({checks,...counts})
