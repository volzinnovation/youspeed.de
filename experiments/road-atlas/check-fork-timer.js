'use strict'
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const fixture = require('./fork-dock.json')
const schedule = require('./fork-timer.js').createTimerReview()
const [a,b,c]=fixture.histories
const sample={dock:{...fixture,histories:[a,c]},stepUs:100,phaseUs:0,errorUs:10,delayUs:20}
const miss=schedule(sample)
assert.equal(miss.result,'grid-miss')
assert.deepEqual(miss.nominalHoldRangesUs,[[110,169]])
assert.deepEqual(miss.phaseRangesUs,[[10,69]])
assert.equal(miss.maxErrorThisPhaseUs,0)
assert.equal(miss.maxErrorEveryPhaseUs,null)
assert.equal(miss.plan,null)
const tuned=schedule({...sample,phaseUs:50})
assert.deepEqual(tuned.plan,{holdUs:150,maxErrorAtHoldUs:29,mostTolerantHoldUs:150,
  gateRangeUs:[605795840,605795860],dockRangeUs:[899999840,899999880]})
assert.equal(tuned.maxErrorThisPhaseUs,29)
const shorter=schedule({...sample,stepUs:60})
assert.equal(shorter.everyPhase,true)
assert.equal(shorter.maxErrorEveryPhaseUs,10)
assert.equal(shorter.maxErrorThisPhaseUs,20)
assert.equal(schedule({...sample,dock:fixture}).result,'no-common-release')

// Walk the original bypass. Score actual arrival times directly. No dock
// review, window projection, phase arithmetic or bisection in this oracle.
const gate=603419700+(116+82)*360000/30
const dock=898346400+(603419700-601766400)
const gap=(first,end=null)=>({lostUs:dock+first,restoredUs:end===null?null:dock+end})
const split=[gap(50,250),gap(300)]
const single=[a,gap(100,199),c]
function capacity(histories,delay) {
  function valid(hold) {
    for (let d=0;d<=delay;d++) {
      const t=dock+hold+d
      if (t>900000000 || histories.some(h=>h && t>=h.lostUs && (h.restoredUs===null || t<h.restoredUs)))
        return false
    }
    return true
  }
  const ok=Array.from({length:301},(_,i)=>valid(i))
  return ok.map((_,hold)=>{
    let radius=0
    while (ok[hold-radius] && ok[hold+radius]) radius++
    return radius-1
  })
}
const unpack=ranges=>ranges.flatMap(([l,r])=>Array.from({length:r-l+1},(_,i)=>l+i))
const nullable=x=>x<0?null:x
let checks=0
for (const histories of [[null],[a,c],[b],single,split,[gap(125,126),gap(95,99)]]) {
  const request={...fixture,histories}
  for (const delayUs of [0,20,101]) {
    const cap=capacity(histories,delayUs)
    for (const stepUs of [1,7,60,99,100,301]) {
      const limits=[], ticks=[]
      for (let phase=0;phase<stepUs;phase++) {
        const times=[]
        for (let tick=phase;tick<=300;tick+=stepUs) times.push(tick)
        limits.push(Math.max(...times.map(t=>cap[t])))
        ticks.push(times)
      }
      for (const errorUs of [0,1,10,101]) {
        const valid=limits.flatMap((limit,index)=>limit>=errorUs?[index]:[])
        for (let phaseUs=0;phaseUs<stepUs;phaseUs++) {
          const result=schedule({dock:request,stepUs,phaseUs,errorUs,delayUs})
          const hold=ticks[phaseUs].find(t=>cap[t]>=errorUs)
          const status=!valid.length?'timing-loss':hold===undefined?'grid-miss':'scheduled'
          assert.equal(result.result,status)
          assert.deepEqual(unpack(result.phaseRangesUs),valid)
          assert.equal(result.phaseCount,valid.length)
          assert.equal(result.everyPhase,valid.length===stepUs)
          assert.equal(result.maxErrorThisPhaseUs,nullable(limits[phaseUs]))
          assert.equal(result.maxErrorEveryPhaseUs,nullable(Math.min(...limits)))
          assert.deepEqual(result.plan,hold===undefined?null:{
            holdUs:hold,maxErrorAtHoldUs:cap[hold],
            mostTolerantHoldUs:ticks[phaseUs].find(t=>cap[t]===limits[phaseUs]),
            gateRangeUs:[gate+hold-errorUs,gate+hold+errorUs],
            dockRangeUs:[dock+hold-errorUs,dock+hold+errorUs+delayUs]
          })
          checks++
        }
      }
    }
  }
}
// An endpoint-only check accepts both 0 and 300 despite the intervening outage.
assert.equal(schedule({...sample,dock:{...fixture,histories:[b]},delayUs:300,errorUs:0}).result,'timing-loss')
// The bridge has 22.346700 s slack. Try a full second timer and 10 s added travel.
const bridge={dock:{...fixture,branch:'bridge',histories:[null]},
  stepUs:1000000,phaseUs:0,errorUs:1000000,delayUs:10000000}
const slow=schedule(bridge)
assert.equal(slow.plan.holdUs,1000000)
assert.equal(slow.plan.maxErrorAtHoldUs,1000000)
assert.equal(slow.plan.mostTolerantHoldUs,6000000)
assert.deepEqual(slow.plan.dockRangeUs,[877653300,889653300])
assert.equal(slow.maxErrorEveryPhaseUs,5673350)
assert.equal(slow.maxErrorThisPhaseUs,6000000)
assert.equal(schedule({...bridge,errorUs:5673351}).everyPhase,false)
assert.equal(schedule({...bridge,stepUs:60e6,phaseUs:60e6-1}).plan,null)
for (const patch of [{stepUs:0},{stepUs:60e6+1},{phaseUs:100},{phaseUs:-1},{errorUs:true},
  {errorUs:0.5},{delayUs:null},{delayUs:-1},{delayUs:NaN},{jitter:2},
  {dock:{...fixture,synthetic:false}},{dock:{...fixture,branch:'uncommitted'}}])
  assert.throws(()=>schedule({...sample,...patch}),RangeError)
const run=(...args)=>spawnSync(process.execPath,[require.resolve('./fork-timer.js'),...args],
  {input:JSON.stringify(sample),encoding:'utf8',timeout:20000})
const selected=JSON.parse(run().stdout)
assert.deepEqual(selected.miss,miss)
assert.deepEqual(selected.bridge,slow)
assert.equal(selected.split.phaseCount,100)
assert.deepEqual(selected.faster.phaseRangesUs,[[0,49],[52,98]])
assert.deepEqual(JSON.parse(run('--stdin').stdout),miss)
assert.match(run('--bericht').stdout,/Keine Fahranweisung[\s\S]*97 ab/)
assert.equal(run('--unknown').status,2)
console.log({checks,phaseCounts:[selected.split.phaseCount,selected.faster.phaseCount]})
