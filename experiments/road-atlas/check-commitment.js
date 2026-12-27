'use strict'
const assert = require('node:assert/strict')
const { createHash } = require('node:crypto')
const { execFileSync } = require('node:child_process')
const { join } = require('node:path')
const { createCommitment } = require('./commitment.js')
const { loadStudy } = require('./incident.js')
const { experiment } = require('./departures.js')
const bodies = require('./fleet-samples.js')
const input = require('./commitment.json')
const replay = createCommitment()
const {roads,plan} = loadStudy()
const close = (x,y) => assert.ok(Math.abs(x-y)<1e-8,x+' vs '+y)
const east = frame => frame.alternatives.find(a => a.stop === 'Ost')
const result = replay(input)
const at = age => result.history.find(a => a.age === age)
assert.equal(at(540).selected,'Ost')
assert.equal(at(541).reason,'awaiting-evidence')
assert.equal(at(542).selected,'Ost')
assert.equal(east(at(542)).ageAtDock,899.7152)
assert.equal(east(at(542)).atDockKWh,4)
assert.equal(east(at(543)).reason,'stale-at-dock')
assert.equal(at(543).selected,null)
assert.equal(at(544).selected,'Mitte')
assert.equal(at(545).reason,'withdrawn-road')
assert.equal(at(546).reason,'withdrawn-road')

// A later withdrawal or reopening cannot change a prior synthetic decision.
for (const row of result.history) {
  const age = row.age
  const messages = input.timing.messages.filter(m=>m.received<=age)
  const timing = {...input.timing,queries:[age],messages}
  const withdrawnAtS = {feed:null,road:age>=545?545:null}
  assert.deepEqual(replay({...input,timing,withdrawnAtS}).history,[row])
  if (row.selected) {
    const winner = row.alternatives.find(a=>a.stop===row.selected)
    assert.equal(winner.connector,'synthetic-connector')
    const others = row.alternatives.filter(a=>a.reason==='later')
    assert.ok(others.length && others.every(a=>a.arrivalS[0]>winner.arrivalS[1]))
  }
}

// Exhaust every walk from the raw Karlsruhe records with at most 2,072.5 m
// of road to Ost. Relax reverse distances on a superset for pruning. There
// is no time-based pruning, dominance check or call to the routing solver.
function exhaustive() {
  const edges = roads.nodes.map(()=>[])
  for (const [a,b,id,,,f,r,tags,meters] of roads.edges) {
    const dm = Math.round(meters*10)
    close(dm,meters*10)
    assert.ok(dm>0)
    if (f>0) edges[a].push({to:b,id,dm,tags,speed:f})
    if (r>0) edges[b].push({to:a,id,dm,tags,speed:r})
  }
  const remaining = roads.nodes.map(()=>Infinity)
  remaining[5026] = 0
  let changed = true
  while (changed) {
    changed = false
    for (const [i,list] of edges.entries()) for (const e of list) {
      const bound = e.dm + remaining[e.to]
      if (bound < remaining[i]) {
        remaining[i] = bound
        changed = true
      }
    }
  }
  const queue = [{node:2644,dm:0,ticks:0,bridge:false}]
  const paths = []
  for (const {node,dm,ticks,bridge} of queue) {
    assert.ok(queue.length<10000)
    if (node === 5026) {
      // 70,000 ticks/s, 20 mWh/dm, 80 m link, 150 s inbound.
      assert.equal(ticks*100%7,0)
      paths.push({energy:4000000+(dm+800)*20,us:150000000+ticks*100/7,bridge})
      continue
    }
    for (const e of edges[node]) {
      if (dm+e.dm+remaining[e.to]>20725) continue
      // Only a constant or this overnight limit occurs on a surviving walk.
      let speed = e.speed
      if (Object.keys(e.tags).length) {
        assert.deepEqual(e.tags,{'maxspeed:conditional':'30 @ (22:00-06:00)'})
        speed = 30
      }
      const time = e.dm*25200/speed
      assert.ok(Number.isSafeInteger(time))
      queue.push({node:e.to,dm:dm+e.dm,ticks:ticks+time,bridge:bridge||e.id===4818690})
    }
  }
  return paths.sort((a,b)=>a.us-b.us)
}

const paths = exhaustive()
assert.deepEqual(paths,[
  {energy:4430500,us:335368800,bridge:true},
  {energy:4430120,us:357715200,bridge:false}
])

function paired(age,closed) {
  const messages = ['road','feed'].map(source => ({
    issued:age,received:age,source,value:source==='feed'?'outage':closed?'closed':'open'
  }))
  return {...input.timing,schedule:[age],queries:[age],messages}
}

let trials=0, choices=0
for (const age of [541,542,543]) for (const closed of [false,true]) {
  const timing = paired(age,closed)
  for (const initialMilliWh of [4430119,4430120,4430121,4430499,4430500]) {
    const caps = paths.flatMap(p=>[-1,0,1].map(delta=>age*1e6+p.us+delta))
    for (const feedThroughUs of [...caps,900000000].filter(t=>t<=900000000)) {
      const live = paths.filter(p=>!(closed&&p.bridge)&&p.energy<=initialMilliWh)
      const best = live.find(p=>age*1e6+p.us<=feedThroughUs)
      const [row] = replay({...input,timing,initialMilliWh,feedThroughUs}).history
      assert.equal(row.selected,best?'Ost':null)
      if (best) {
        choices++
        assert.equal(east(row).bridgeInbound,best.bridge)
        close(east(row).ageAtDock,age+best.us/1e6)
        close(east(row).atDockKWh,4+(initialMilliWh-best.energy)/1e6)
      } else {
        assert.equal(east(row).reason,live.length?'stale-at-dock':'reserve-before-charge')
      }
      trials++
    }
  }
}

// Equality at the decision clock is valid for expiry, invalid for withdrawal.
const timing = paired(542,false)
const one = patch => replay({...input,timing,...patch}).history[0]
assert.equal(one({roadThroughS:542}).selected,'Ost')
assert.equal(one({roadThroughS:541}).reason,'expired-road')
assert.equal(one({feedThroughUs:541999999}).reason,'expired-feed')
for (const source of ['feed','road']) {
  for (const t of [541,542,543]) {
    const withdrawnAtS = {feed:null,road:null,[source]:t}
    const row = one({withdrawnAtS})
    if (t===543) assert.equal(row.selected,'Ost')
    else assert.deepEqual(row,{age:542,selected:null,reason:'withdrawn-'+source})
  }
}
const conflict = {...timing,messages:[...timing.messages,{...timing.messages[0],value:'closed'}]}
assert.deepEqual(one({timing:conflict}),{age:542,selected:null,reason:'conflicting-evidence'})
for (const patch of [{initialMilliWh:4.43},{initialMilliWh:30000001},{feedThroughUs:900000001},
    {roadThroughS:null},{withdrawnAtS:{'feed,road':null}},{withdrawnAtS:{feed:0,road:-1}},
    {synthetic:false},{extra:1}]) assert.throws(()=>one(patch),RangeError)

// The fixed energy addition must hold on both inbound paths, with no
// substituted charge target, and on both endpoints of the W3 wait range.
for (const initialMilliWh of [4430120,4430500,18000000]) for (const closed of [false,true])
  for (const body of Object.values(bodies)) {
    const route = plan(body,542,closed,{initialMilliWh,feedThroughUs:900000000})
    if (!body.ranking.length) assert.equal(route.selected,null)
    for (const alt of route.alternatives.filter(a=>a.fast)) for (const run of [alt.fast,alt.slow]) {
      close(run.charge.addedKWh,30)
      const dm = Math.round((run.inbound.meters+run.outbound.meters+160)*10)
      close(run.finalKWh,30+(initialMilliWh-20*dm)/1e6)
      assert.ok(run.atDockKWh>=4 && run.finalKWh>=4)
    }
  }
const model = experiment(roads)
assert.equal(model.addEnergy({curve:[[0.5,50],[1,30]]},900,30).reason,'unsupported-addition')

// Direct regression for the original A4 fixed-target API.
const fixed = {from:2644,to:6256,day:6,start:542,wet:false,flip:null,closures:[],
  capacityKWh:60,initialKWh:4.43012,reserveKWh:4,whPerKm:200,curve:[[1,180]],
  targetKWh:34,queueSeconds:60,
  stop:{kind:'synthetic-connector',node:5026,powerKW:150,eachWayMeters:80,eachWaySeconds:150}}
assert.equal(model.reserve(fixed,357.7152).status,'modeled')
assert.equal(model.reserve(fixed,357.715199).reason,'stale-at-dock')
assert.equal(model.addEnergy({...fixed,initialKWh:30.000001},900,30).reason,'unknown-battery')

const cli = (file,args=[],stdin) => execFileSync(process.execPath,[join(__dirname,file),...args],
  {input:stdin,encoding:'utf8',timeout:15000})
assert.deepEqual(JSON.parse(cli('commitment.js')),result)
assert.deepEqual(JSON.parse(cli('commitment.js',['--stdin'],JSON.stringify(input))),result)
for (const [name,sha] of [
  ['departures.js','1e5ce93969a290bcb28e26ae025e8641390930b3badd85abb172880cfd1f28a0'],
  ['fleet-routes.js','bc5db1e0f4c2050d6a8b4c01a2d09b5188f303edaa2e09e52632cbbbf27491a5'],
  ['incident-timing.js','8b41fbf90bcec9105f684d4a19238f44008b913c8665675f87b30dd51f4ebe39']
]) assert.equal(createHash('sha256').update(cli(name)).digest('hex'),sha)
console.log(JSON.stringify({synthetic:true,paths,trials,choices}))
