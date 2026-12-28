'use strict'
// Independent integer check on the frozen Karlsruhe roads, dry Sunday only.
// Both access legs, the outage feed and the battery are synthetic.
const assert = require('node:assert/strict')
const { roads, plan, way } = require('./incident.js').loadStudy()
const { experiment } = require('./departures.js')
const { outage } = require('./fleet-samples.js')
const model = experiment(roads)
const T = 210000000 // ticks per second, 210 per microsecond
const close = (x,y) => assert.ok(Math.abs(x-y)<1e-9, x+' vs '+y)
const arcs = []
for (const [section,[a,b,id,,,f,r,tags,meters]] of roads.edges.entries()) {
  const dm = Math.round(meters*10)
  close(dm,meters*10)
  for (const [u,v,speed,dir] of [[a,b,f,'forward'],[b,a,r,'backward']]) {
    if (speed<=0) continue
    const rule = tags['maxspeed:'+dir+':conditional'] ?? tags['maxspeed:conditional']
    if (rule==='30 @ (hgv AND maxweight>7.5)') continue // unresolved
    const night = rule==='30 @ (22:00-06:00)'
    if (night) assert.equal(speed,50)
    else if (rule) assert.match(rule,/^(50 @ wet|100 @ wet|30 @ \(Mo-Fr 07:00-(15|17|18):00\))$/)
    arcs.push({u,v,bridge:id===way,dm,speed,night,section})
  }
}

// A decimetre costs 0.36 s at 1 km/h. Split work exactly at the speed
// change inside an edge. All tested legs finish within the same Sunday.
function exit(t,e) {
  const work = e.dm*75600000
  if (!e.night) return t+work/e.speed
  if (t>=79200*T) return t+work/30
  const morning = t<21600*T
  const change = (morning?21600:79200)*T
  const before = morning?30:50
  const left = work-(change-t)*before
  return left<=0?t+work/before:change+left/(morning?50:30)
}

// Repeated full scans minimizing a single metric. On approach we keep
// separate layers before and after the first fictional bridge crossing.
// No calls to the graph builder, timed network or battery model here.
function bestLeg(start,inbound,closed=false,distance=false) {
  const n = roads.nodes.length
  const best = Array(inbound?2*n:n).fill(null)
  const dest = inbound?5026:6256
  best[inbound?2644:5026] = {t:start,dm:0,changes:[]}
  let changed = true
  while (changed) {
    changed = false
    for (const e of arcs) {
      if (closed && e.bridge) continue
      for (let layer=0;layer<best.length;layer+=n) {
        const p = best[e.u+layer]
        if (!p || (!inbound && best[dest] && p.t>=best[dest].t)) continue
        const v = e.v+(inbound && e.bridge?n:layer)
        const t = exit(p.t,e), dm = p.dm+e.dm
        assert.ok(Number.isSafeInteger(t) && t<86400*T)
        if (best[v] && (distance?dm>=best[v].dm:t>=best[v].t)) continue
        let changes = p.changes
        if (e.night) for (const [at,kmh] of [[21600,50],[79200,30]]) {
          if (p.t<at*T && at*T<t) changes = [...changes,{section:e.section,at,kmh}]
        }
        best[v] = {t,dm,changes}
        changed = true
      }
    }
  }
  return inbound?[best[dest],best[dest+n]]:best[dest]
}

const shortest = bestLeg(0,true,false,true)
assert.deepEqual(shortest.map(p=>p.dm),[20706,20725])
function approaches(start) {
  const paths = bestLeg(start*T,true)
  // The fastest road in each layer also minimizes consumption there.
  // Hence both objectives are attained together on these fixtures.
  assert.deepEqual(paths.map(p=>p.dm),shortest.map(p=>p.dm))
  return paths.map(({t,dm},bridge)=>{
    const dockUs = (t-start*T)/210+150000000
    assert.ok(Number.isSafeInteger(dockUs))
    return {dm,dockUs,bridge:Boolean(bridge)}
  })
}

const onward = new Map()
function reference(start,paths,closed,initial,target,queue,limit) {
  const possible = []
  for (const {dm,dockUs,bridge} of paths) {
    if ((closed && bridge) || dockUs>limit) continue
    const at = initial-20*(dm+800) // 200 Wh/km, 80 m link
    if (at<4000000) continue
    const added = target===null?30000000:Math.max(0,target-at)
    const wait = added?queue:0
    // A5 adds 30 kWh at 120 kW. A4 targets a level at 150 kW.
    const chargeUs = added*(target===null?30:24)
    const resumeUs = dockUs+(150+wait)*1e6+chargeUs
    const depart = start*T+resumeUs*210
    const key = [depart,closed].join('/')
    if (!onward.has(key)) onward.set(key,bestLeg(depart,false,closed))
    const out = onward.get(key)
    const final = at+added-20*(out.dm+800)
    assert.ok(final>=4000000) // fastest outbound remains feasible here
    const changes = out.changes.map(({section,at,kmh})=>({section,elapsed:at-start,kmh}))
    possible.push({dm,at,added,wait,chargeUs,resumeUs,final,arrival:out.t/T,changes})
  }
  return possible.sort((a,b)=>a.arrival-b.arrival)[0]
}

function check(run,r) {
  assert.equal(run.status,'modeled')
  close(run.inbound.meters,r.dm/10)
  close(run.atDockKWh,r.at/1e6)
  close(run.charge.addedKWh,r.added/1e6)
  if (!r.added) assert.deepEqual(run.charge,{bands:[],seconds:0,addedKWh:0})
  assert.equal(run.wait,r.wait)
  close(run.charge.seconds,r.chargeUs/1e6)
  close(run.resume,r.resumeUs/1e6)
  close(run.arrival,r.arrival)
  close(run.finalKWh,r.final/1e6)
  assert.deepEqual(run.outbound.changes,r.changes)
}

const base = {from:2644,to:6256,day:6,wet:false,flip:null,capacityKWh:60,
  reserveKWh:4,whPerKm:200,curve:[[1,180]],
  stop:{kind:'synthetic-connector',node:5026,powerKW:150,eachWayMeters:80,eachWaySeconds:150}}
let trials=0, modeled=0
const switches = {30:0,50:0}
for (const start of [542,21080,21100,78630,78660,78680]) {
  const paths = approaches(start)
  const limits = paths.flatMap(p=>[-1,0,1].map(d=>p.dockUs+d))
  for (const closed of [false,true]) for (const queueSeconds of [0,300])
    for (const [tie,target] of [[8160120,7730000],[5460500,5030000]]) for (const d of [-1,0,1]) {
      const initial = tie+d
      const p = {...base,start,closures:closed?[way]:[],initialKWh:initial/1e6,
        targetKWh:target/1e6,queueSeconds}
      const fastest = paths.filter(a=>!closed||!a.bridge).sort((a,b)=>a.dockUs-b.dockUs)[0]
      check(model.simulate(p),reference(start,[fastest],closed,initial,target,queueSeconds,Infinity))
      for (const limit of limits) {
        const r = reference(start,paths,closed,initial,target,queueSeconds,limit)
        const run = model.reserve(p,limit/1e6)
        trials++
        if (!r) {
          assert.equal(run.reason,'stale-at-dock')
          continue
        }
        check(run,r)
        modeled++
        for (const change of r.changes) switches[change.kmh]++
      }
    }
}
assert.ok(switches[30]>0 && switches[50]>0)

// At 21:50:30 the exact target saves the full queue and meets 22:00.
// One milliWh less or one microsecond less validity changes that answer.
function marginUs(initialMilliWh,dockUs) {
  const p = {...base,start:78630,closures:[],initialKWh:initialMilliWh/1e6,
    targetKWh:7.73,queueSeconds:300}
  const run = model.reserve(p,dockUs/1e6)
  return Math.round((79200-run.arrival)*1e6)
}
const margin = {tie:marginUs(8160120,355094400),lessEnergy:marginUs(8160119,355094400),
  earlierExpiry:marginUs(8160120,355094399)}
assert.deepEqual(margin,{tie:1264800,lessEnergy:-291681144,earlierExpiry:-291681120})

// Do not reuse the much wider reserve tolerance to waive a genuine charge.
const tiny = model.reserve({...base,start:78630,closures:[way],initialKWh:8.16012-1e-12,
  targetKWh:7.73,queueSeconds:300})
assert.ok(tiny.charge.addedKWh>0 && tiny.charge.addedKWh<2e-12)
assert.equal(tiny.wait,300)

// A5 dispatch at the same levels must still add the full request, even
// where a fixed A4 target would skip both charging and waiting.
let dispatch=0, selected=0
for (const start of [542,543]) {
  const paths = approaches(start)
  for (const closed of [false,true]) for (const initialMilliWh of [4430120,5460500,8160120])
    for (const limit of [paths[0].dockUs-1,paths[0].dockUs,(900-start)*1e6]) {
      const feedThroughUs = start*1e6+limit
      if (feedThroughUs>900000000) continue
      const route = plan(outage,start,closed,{initialMilliWh,feedThroughUs})
      const east = route.alternatives.find(a=>a.stop==='Ost')
      const r = reference(start,paths,closed,initialMilliWh,null,60,limit)
      assert.equal(route.selected,r?'Ost':null)
      dispatch++
      if (r) {
        check(east.fast,r)
        check(east.slow,r)
        selected++
      } else assert.equal(east.reason,'stale-at-dock')
    }
}
console.log(JSON.stringify({synthetic:true,trials,modeled,switches,dispatch,selected,marginUs:margin}))
