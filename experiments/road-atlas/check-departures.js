'use strict'
const assert=require('node:assert/strict')
const fs=require('node:fs')
const path=require('node:path')
const {charging,experiment,demonstration}=require('./departures.js')
const {timedNetwork}=require('./journey.js')
const makeGraph=require('./graph.js')
const close=(a,b)=>assert.ok(Math.abs(a-b)<1e-7,a+' vs '+b)
const tapered=[[0.6,110],[0.8,60],[1,30]]
const session=charging(60,30,55,100,tapered)
close(session.seconds,216+720+840)
assert.deepEqual(session.bands.map(b=>b.kW),[100,60,30])
close(session.addedKWh,25)
close(charging(60,35,48,30,tapered).seconds,13*120)
close(charging(60,55,50,100,tapered).seconds,0)
for(const bad of [[],[[0.8,30]],[[1,0]],[[1,50],[1,30]],[[0.8,70],[0.5,50],[1,20]],
  [[1,Infinity]],[[1,null]],null])assert.equal(charging(60,30,55,100,bad),null)

const edge=(u,v,id,length,base,condition)=>[u,v,id,'test','residential',base,-1,
  condition?{'maxspeed:conditional':condition}:{},length,[]]
const network=rule=>({nodes:[[],[],[]],edges:[edge(0,1,1,1000,36),edge(1,2,2,500,36,rule)]})
const night=network('18 @ (22:00-06:00)')
const {simulate,sample}=experiment(night)
const stop={kind:'synthetic-connector',node:1,powerKW:36,eachWayMeters:100,eachWaySeconds:10}
const plan={from:0,to:2,day:0,start:79200-221,wet:false,flip:null,closures:[],stop,
  initialKWh:5.2,targetKWh:6,reserveKWh:2,capacityKWh:20,whPerKm:100,curve:[[1,60]],queueSeconds:0}
const run=simulate(plan)
assert.equal(run.status,'modeled')
close(run.atDockKWh,5.09)
close(run.finalKWh,5.94)
close(run.resume,211)
close(run.outbound.seconds,90) // first 100 m before 22:00, last 400 m after
assert.deepEqual(run.outbound.changes,[{section:1,elapsed:221,kmh:18}])
close(simulate({...plan,queueSeconds:0.25}).outbound.seconds,90.25)
close(simulate({...plan,queueSeconds:10}).outbound.seconds,100)
close(simulate({...plan,queueSeconds:200,targetKWh:5}).wait,0)

// The weather switch is timed from trip start, including the stationary period.
const rain=experiment(network('18 @ wet')).simulate
close(rain({...plan,flip:105}).outbound.seconds,100)
close(rain({...plan,flip:231}).outbound.seconds,80)
const week=experiment(network('18 @ (Mo-Fr 00:00-01:00)')).simulate
close(week({...plan,start:86300,day:6}).outbound.seconds,100)
close(week({...plan,start:86300,day:4}).outbound.seconds,50)
const late=week({...plan,start:86300,day:6})
assert.ok(late.arrival>86400)
close(late.arrival,86300+311)

// Independent discrete integration of this 500 m road in 0.5 s increments.
// Integer departure and queue choices keep the section endpoints on that grid.
let checked=0
for(let start=79200-360;start<=79200-120;start+=3)for(const queueSeconds of [0,5,60,120]){
  let arrival=start+211+queueSeconds,meters=0
  while(meters<500){
    meters+=arrival<79200?5:2.5
    arrival+=0.5
  }
  close(simulate({...plan,start,queueSeconds}).arrival,arrival)
  checked++
}

for(const [change,reason] of [
  [{queueSeconds:null},'unknown-queue'],[{queueSeconds:Infinity},'unknown-queue'],
  [{initialKWh:NaN},'unknown-battery'],[{targetKWh:21},'unknown-battery'],
  [{curve:[]},'unknown-charging-curve-or-power'],[{stop:{...stop,powerKW:0}},'unknown-charging-curve-or-power'],
  [{stop:{...stop,evidence:'proximity_only'}},'unverified-entrance'],
  [{stop:{entrance:'unknown',node:1}},'unverified-entrance'],
  [{stop:{...stop,eachWaySeconds:null}},'unknown-connector'],
  [{closures:[999]},'unknown-closure'],[{closures:[1]},'no-supported-inbound-path'],
  [{closures:[2]},'no-supported-outbound-path'],[{day:7},'unknown-clock-or-weather'],
  [{wet:undefined},'unknown-clock-or-weather'],[{to:3},'unknown-node']
]){
  const result=simulate({...plan,...change})
  assert.deepEqual(result,{status:'abstain',synthetic:true,reason})
}
const unresolved=experiment(network('30 @ (hgv AND maxweight>7.5)')).simulate(plan)
assert.equal(unresolved.reason,'no-supported-outbound-path')
const absent=network()
absent.edges[0][5]=0
assert.equal(experiment(absent).simulate(plan).reason,'no-supported-inbound-path')
assert.equal(simulate({...plan,initialKWh:2.1}).reason,'reserve-before-charge')
assert.equal(simulate({...plan,initialKWh:2.11,targetKWh:2.05}).reason,'reserve-after-charge')
close(simulate({...plan,initialKWh:2.11,targetKWh:2.06}).finalKWh,2)
const [partial]=sample(plan,[plan.start],[{}, {initialKWh:2.1}, {queueSeconds:null}])
assert.equal(partial.modeled,1)
assert.equal(partial.arrivalRange,null)
assert.deepEqual(partial.outcomes.map(r=>r.status),['modeled','infeasible','abstain'])
assert.throws(()=>sample(plan,[],[{}]),RangeError)

const region=JSON.parse(fs.readFileSync(path.join(__dirname,'karlsruhe.js'),'utf8').trim()
  .replace(/^const region = /,'').replace(/;$/,''))
const old=JSON.stringify(region)
const demo=demonstration(region)
assert.equal(demo.cases.length,16)
assert.equal(demo.windows.length,4)
const bounds=[[78645.8868,79573.17],[78945.8868,79873.17],[79250.1156,80173.17],[79561.17,80473.17]]
const open=timedNetwork(region,makeGraph)
const filtered=timedNetwork({...region,edges:region.edges.filter(e=>e[2]!==334699573)},makeGraph)
for(const [index,row] of demo.windows.entries()){
  assert.equal(row.modeled,16)
  row.arrivalRange.forEach((value,i)=>close(value,bounds[index][i]))
  for(const [i,outcome] of row.outcomes.entries()){
    const variant=demo.cases[i]
    const network=variant.closures.length?filtered:open
    const first=network.compare(2644,5026,{start:row.start,strict:true}).timed
    close(outcome.inbound.seconds,first.seconds)
    for(const edge of [...outcome.inbound.sections,...outcome.outbound.sections])
      assert.ok(!variant.closures.includes(region.edges[edge][2]))
    const meters=outcome.inbound.meters+outcome.outbound.meters+160
    close(variant.initialKWh+outcome.charge.addedKWh-outcome.finalKWh,meters*0.0002)
    close(outcome.arrival,row.start+first.seconds+60+variant.queueSeconds+
      outcome.charge.seconds+outcome.outbound.seconds)
  }
}
assert.equal(JSON.stringify(region),old)
console.log('PASS:',checked,'independent clock cases, 64 Karlsruhe runs, charge bands, reserve, closures and uncertainty')
