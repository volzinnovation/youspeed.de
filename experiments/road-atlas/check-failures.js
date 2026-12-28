'use strict'
const assert=require('node:assert/strict')
const fs=require('node:fs')
const path=require('node:path')
const {failureStudy,evaluateChoices}=require('./failures.js')
const {experiment}=require('./departures.js')
const data=JSON.parse(fs.readFileSync(path.join(__dirname,'karlsruhe.js'),'utf8').trim()
  .replace(/^const region = /,'').replace(/;$/,''))
const study=failureStudy(data)
const before=JSON.stringify(study)
const close=(a,b)=>assert.ok(Math.abs(a-b)<1e-6,a+' vs '+b)
assert.equal(study.synthetic,true)
assert.equal(study.cases.length,16)
assert.equal(new Set(study.cases.map(c=>JSON.stringify(c))).size,16)
assert.deepEqual(study.alternatives.map(d=>d.id),['A','B','C'])

// Separate runs on graphs with the closed way physically removed. An unchosen
// dock's queue must not affect the route, consumption or arrival at this one.
const full=experiment(data)
const blocked=experiment({...data,edges:data.edges.filter(e=>e[2]!==4818690)})
let runs=0
for(const dock of study.alternatives){
  assert.equal(dock.stop.kind,'synthetic-connector')
  const [x,y]=data.nodes[2644],[u,v]=data.nodes[dock.stop.node]
  close(dock.straightMeters,Math.sqrt((x-u)**2+(y-v)**2))
  for(const [i,c] of study.cases.entries()){
    const actual=dock.outcomes[i]
    assert.equal(actual.status,'modeled')
    const delay=c.wait[dock.id]
    assert.ok(delay===0||delay===120)
    assert.equal(actual.wait,delay)
    assert.deepEqual(c.closures,c.closures.length?[4818690]:[])
    const reference=(c.closures.length?blocked:full).simulate({...study.base,
      closures:[],stop:dock.stop,queueSeconds:delay})
    close(reference.arrival,actual.arrival)
    close(reference.finalKWh,actual.finalKWh)
    close(actual.arrival,78480+actual.inbound.seconds+60+delay+
      (48-actual.atDockKWh)*3600/dock.stop.powerKW+actual.outbound.seconds)
    for(const edge of [...actual.inbound.sections,...actual.outbound.sections])
      assert.ok(!c.closures.includes(data.edges[edge][2]))
    runs++
  }
}

const basic=evaluateChoices(study)
assert.deepEqual(basic.choices,{nearest:'A',fastest:'B',robust:'C'})
assert.deepEqual(basic.byDock.map(d=>d.misses),[4,6,0])
assert.equal(basic.status,'covered')
assert.equal(basic.pairs.length,10)
const closure=basic.pairs.find(p=>p.changedCase===4)
assert.equal(closure.strategy,'fastest')
close(closure.savedSeconds,55.69008)
close(closure.lateSeconds,24.98304)
close(closure.robustMarginSeconds,2.0472)
close(closure.changeSeconds.inbound,101.4048)
close(closure.changeSeconds.charge,6.76032)
const near=basic.pairs.find(p=>p.changedCase===2)
assert.equal(near.strategy,'nearest')
close(near.savedSeconds,29.970685714)
close(near.lateSeconds,62.537314286)
assert.equal(study.alternatives[2].outcomes[4].outbound.changes[0].section,4579)
const broad=evaluateChoices(study,79260,true)
assert.deepEqual(broad.choices,{nearest:'A',fastest:'B',robust:'A'})
assert.deepEqual(broad.byDock.map(d=>d.misses),[8,12,8])
assert.equal(broad.status,'no-universal-choice')

// Test every observed arrival and either side. A universal choice exists
// exactly when one fixed stop meets the deadline in all included cases.
let checks=0
for(const expose of [false,true]){
  const size=expose?16:8
  const docks=study.alternatives
  const worst=d=>Math.max(...d.outcomes.slice(0,size).map(r=>r.arrival))
  const times=new Set(docks.flatMap(d=>d.outcomes.slice(0,size).map(r=>r.arrival)))
  for(const time of times)for(const epsilon of [-0.001,0,0.001]){
    const deadline=time+epsilon
    const result=evaluateChoices(study,deadline,expose)
    assert.equal(result.indexes.length,size)
    assert.equal(result.status==='covered',docks.some(d=>worst(d)<=deadline))
    const pick=key=>docks.find(d=>d.id===result.choices[key])
    const robust=pick('robust')
    for(const d of docks){
      assert.ok(worst(robust)<=worst(d))
      assert.ok(pick('fastest').outcomes[0].arrival<=d.outcomes[0].arrival)
      assert.ok(pick('nearest').straightMeters<=d.straightMeters)
    }
    const pairs=[]
    for(const key of ['fastest','nearest'])for(let i=1;i<size;i++){
      const alt=pick(key)
      if(alt.outcomes[0].arrival<robust.outcomes[0].arrival&&robust.outcomes[0].arrival<=deadline&&
        alt.outcomes[i].arrival>deadline&&robust.outcomes[i].arrival<=deadline)pairs.push([key,i])
    }
    assert.deepEqual(result.pairs.map(p=>[p.strategy,p.changedCase]),pairs)
    for(const pair of result.pairs){
      const outcomes=pick(pair.strategy).outcomes
      const change=outcomes[pair.changedCase].arrival-outcomes[0].arrival
      close(Object.values(pair.changeSeconds).reduce((a,b)=>a+b,0),change)
    }
    checks++
  }
}
assert.equal(JSON.stringify(study),before)
for(const status of ['abstain','infeasible']){
  const missing=JSON.parse(before)
  missing.alternatives[1].outcomes[9]={status}
  assert.deepEqual(evaluateChoices(missing),basic)
  const unknown=evaluateChoices(missing,79260,true)
  assert.equal(unknown.status,'abstain')
  assert.equal(unknown.choices,null)
  assert.equal(unknown.byDock[1].misses,null)
  assert.deepEqual(unknown.pairs,[])
}
assert.throws(()=>evaluateChoices(study,NaN),RangeError)
assert.throws(()=>evaluateChoices(study,78479),RangeError)
console.log('PASS:',runs,'dock runs,',checks,'deadline boundaries, paired failures, incomplete evidence')
