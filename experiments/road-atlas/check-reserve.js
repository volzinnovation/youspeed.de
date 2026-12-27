'use strict'
const assert = require('node:assert/strict')
const { experiment } = require('./departures.js')
const { enumerate } = require('./path-reference.js')
const { loadStudy } = require('./incident.js')
const close = (x,y) => assert.ok(Math.abs(x-y)<1e-7,x+' vs '+y)
const edge = (a,b,id,meters,base,condition) => [a,b,id,'synthetic','residential',base,-1,
  condition ? {'maxspeed:conditional':condition} : {},meters,[]]
const plan = {from:0,to:3,start:43200,day:0,wet:false,flip:null,closures:[],
  capacityKWh:50,initialKWh:4.2,targetKWh:5,reserveKWh:4,whPerKm:200,queueSeconds:0,
  curve:[[1,60]],stop:{kind:'synthetic-connector',node:1,powerKW:40,eachWayMeters:50,eachWaySeconds:10}}
const approach = [edge(0,1,10,1200,90),edge(0,2,11,300,30),edge(2,1,12,300,30)]
const small = experiment({nodes:[[],[],[],[]],edges:[...approach,edge(1,3,13,200,30)]})

// Keep the A4 baseline. Recover the slower feasible path with both ways open.
assert.equal(small.simulate(plan).reason,'reserve-before-charge')
const recovered = small.reserve(plan,82)
assert.deepEqual(recovered.inbound.sections,[1,2])
close(recovered.atDockKWh,4.07)
close(recovered.seconds,199.7)
assert.equal(small.reserve(plan,81.999).reason,'stale-at-dock')
assert.equal(small.reserve({...plan,closures:[11]}).reason,'reserve-before-charge')
assert.equal(small.reserve({...plan,queueSeconds:null}).reason,'unknown-queue')
for (const invalid of [-1,NaN,null,Infinity,'82'])
  assert.equal(small.reserve(plan,invalid).reason,'unknown-dock-limit')

// Both routes reach the stop. The later one can skip the queue entirely.
const queued = {...plan,initialKWh:4.3,targetKWh:4.15,queueSeconds:300}
const quick = small.reserve(queued)
assert.equal(quick.wait,0)
assert.equal(quick.charge.addedKWh,0)
assert.ok(quick.seconds < small.simulate(queued).seconds)
assert.equal(small.reserve(queued,81).wait,300)

// The paths can merge before the dock. Keeping only the fastest arrival
// at the intermediate junction would also lose the viable prefix.
const joined = experiment({nodes:[[],[],[],[],[]],edges:[
  ...approach,edge(1,4,13,300,36),edge(4,3,14,100,36)]})
const merge = joined.reserve({...plan,stop:{...plan.stop,node:4},initialKWh:4.19})
assert.deepEqual(merge.inbound.sections,[1,2,3])
close(merge.atDockKWh,4)

// Independent small-network control. Cross every simple inbound path with
// every simple outbound path at its own departure time. The fixture uses
// 40 kW to 5 kWh and 20 kW above that, 0.2 Wh/m, 50 m per access leg.
function reference(data,p,limit) {
  const clock = {...p,closedWays:new Set(p.closures)}
  const options = []
  for (const a of enumerate(data,0,1,clock)) {
    const at = p.initialKWh-(a.meters+50)/5000
    if (at<4-1e-9 || a.seconds+10>limit) continue
    const target = Math.max(at,p.targetKWh)
    const lower = Math.max(0,Math.min(5,target)-at)
    const upper = Math.max(0,target-Math.max(5,at))
    const offset = a.seconds+20+90*lower+180*upper+(target>at?p.queueSeconds:0)
    for (const b of enumerate(data,1,3,clock,offset)) {
      const final = target-(b.meters+50)/5000
      if (final>=4-1e-9) options.push({a,b,at,final,seconds:offset+b.seconds})
    }
  }
  return options.sort((a,b)=>a.seconds-b.seconds)
}

function exhaustive() {
  const data = {nodes:[[],[],[],[],[],[]],edges:[...approach,
    edge(1,3,13,1200,90,'30 @ wet'),edge(1,4,14,500,36,'18 @ (22:00-06:00)'),
    edge(4,3,15,200,36),edge(2,5,16,50,18),edge(5,1,17,150,18),
    edge(5,2,18,3,12),edge(0,1,19,10,0),edge(4,3,20,1,36,'30 @ unsupported')]}
  const model = experiment(data)
  let queries=0, feasible=0, recovered=0, improved=0
  for (const start of [79100,21500,86380]) for (const flip of [null,140])
    for (const initialKWh of [4.1,4.2,4.3,5.1]) for (const targetKWh of [4.18,4.5,5.6])
      for (const queueSeconds of [0,90.25]) for (const closures of [[],[10],[14],[11,13]])
        for (const limit of [60,85,200]) {
          const p = {...plan,start,flip,initialKWh,targetKWh,queueSeconds,closures,
            capacityKWh:10,curve:[[0.5,60],[1,20]]}
          const all = reference(data,p,limit)
          const actual = model.reserve(p,limit)
          queries++
          assert.equal(actual.status==='modeled',Boolean(all.length),JSON.stringify({p,limit}))
          if (!all.length) continue
          feasible++
          close(actual.seconds,all[0].seconds)
          const exact = all.find(o=>Math.abs(o.seconds-all[0].seconds)<1e-7 &&
            JSON.stringify(o.a.sections)===JSON.stringify(actual.inbound.sections) &&
            JSON.stringify(o.b.sections)===JSON.stringify(actual.outbound.sections))
          assert.ok(exact)
          close(actual.atDockKWh,exact.at)
          close(actual.finalKWh,exact.final)
          const baseline = model.simulate(p)
          if (baseline.status==='infeasible') recovered++
          if (baseline.status==='modeled' && baseline.seconds>actual.seconds+1e-7) improved++
        }
  assert.ok(recovered && improved && feasible<queries)
  return {queries,feasible,recovered,improved}
}

// Deliberately exceed the destination frontier cap with parallel roads.
const wide = {nodes:[[],[],[],[]],edges:Array.from({length:65},(_,i)=>
  edge(0,1,i,100+i,20+i))}
wide.edges.push(edge(1,3,65,20,30))
assert.equal(experiment(wide).reserve(plan).reason,'search-limit')

// Lower bounds independent of the route solver. Relax raw decimetres in
// two layers, before and after the first fictional bridge crossing. Retain
// even unresolved rules with a positive base, making this a superset.
function eastDistance(roads,way) {
  const arcs = []
  for (const [a,b,id,,,f,r,,m] of roads.edges) {
    const dm = Math.round(m*10)
    if (f>0) arcs.push([a,b,id,dm])
    if (r>0) arcs.push([b,a,id,dm])
  }
  const best = roads.nodes.map(()=>[Infinity,Infinity])
  best[2644][0] = 0
  let changed = true
  while (changed) {
    changed = false
    for (const [a,b,id,dm] of arcs) for (let k=0;k<2;k++) {
      const state = id===way ? 1 : k
      const cost = best[a][k]+dm
      if (cost<best[b][state]) {
        best[b][state] = cost
        changed = true
      }
    }
  }
  return best[5026]
}

function expiry() {
  const {roads,way} = loadStudy()
  const model = experiment(roads)
  const east = {...plan,from:2644,to:6256,day:6,start:542,initialKWh:4.4303,
    capacityKWh:60,targetKWh:34,curve:[[1,180]],
    stop:{...plan.stop,node:5026,powerKW:150,eachWayMeters:80,eachWaySeconds:150}}
  const at = (p,age)=>model.reserve({...p,start:age},900-age)
  // 430.3 Wh above reserve minus the connector leaves 2071.5 m of road.
  // No feasible arrival can use the bridge, even when it is open.
  assert.deepEqual(eastDistance(roads,way),[20706,20725])
  close((east.initialKWh-east.reserveKWh)*5000-east.stop.eachWayMeters,2071.5)
  assert.equal(model.simulate(east).reason,'reserve-before-charge')
  const kept = at(east,542)
  assert.deepEqual(kept.inbound,at({...east,closures:[way]},542).inbound)
  close(kept.inbound.meters,2070.6)
  close(kept.atDockKWh,4.00018)
  close(542+kept.inbound.seconds+150,899.7152)
  assert.equal(at(east,543).reason,'stale-at-dock')
  const west = {...east,initialKWh:4.1,targetKWh:4.44,closures:[way],
    stop:{...east.stop,node:324,eachWaySeconds:60}}
  assert.equal(model.simulate(west).reason,'reserve-after-charge')
  const later = at(west,542)
  close(later.outbound.meters,1949.6)
  close(later.finalKWh,4.03408)
  for (const i of [...later.inbound.sections,...later.outbound.sections])
    assert.notEqual(roads.edges[i][2],way)
  // With ample energy, recover all four independently checked A5 boundaries.
  for (const [node,eachWaySeconds,open,closed] of [[5026,150,564,542],[2713,180,625,523]]) {
    for (const closures of [[],[way]]) {
      const p = {...east,initialKWh:18,closures,stop:{...east.stop,node,eachWaySeconds}}
      const last = closures.length ? closed : open
      assert.equal(at(p,last).status,'modeled')
      assert.equal(at(p,last+1).reason,'stale-at-dock')
    }
  }
  return {eastDockS:542+kept.inbound.seconds+150,westFinalKWh:later.finalKWh}
}

console.log(JSON.stringify({synthetic:true,control:exhaustive(),expiry:expiry()},null,2))
