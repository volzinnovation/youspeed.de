'use strict'
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const { join } = require('node:path')
const fixture = require('./enroute-review.json')
const review = require('./enroute-review.js').createEnrouteReview()
const { prepare } = require('./route-review.js').createReview()
const { edges } = require('./incident.js').loadStudy().roads
const hold = reason => ({schema:fixture.schema,synthetic:true,selected:null,reason})
function tryChange(edit,pauseUs=fixture.pauseUs) {
  const input = structuredClone(fixture)
  input.pauseUs = pauseUs
  const {source} = input.departure
  edit(source,source.timing.messages,input.departure)
  return review(input)
}

// Independently walk the pinned paths in integer decimeters and microseconds.
// No network solver, route timestamps or floating energy values in this scan.
function scan(path,start,end) {
  let node=start, us=0, dm=0
  const arrivals = path.map(id=>{
    const [a,b,,,,forward,backward,tags,meters] = edges[id]
    assert.ok(a===node || b===node)
    let speed = a===node?forward:backward
    assert.ok([30,50].includes(speed))
    if (Object.keys(tags).length) {
      assert.deepEqual(tags,{'maxspeed:conditional':'30 @ (22:00-06:00)'})
      speed=30
    }
    node = a===node?b:a
    assert.ok(Number.isInteger(meters*10))
    dm+=meters*10
    us+=meters*10*360000/speed
    assert.ok(Number.isSafeInteger(us))
    return {node,dm,us}
  })
  assert.equal(node,end)
  return arrivals
}
const original = prepare(fixture.departure)
assert.equal(original.selected,'Mitte')
const [west,mid,east] = original.alternatives
const approach = scan(east.inbound,2644,5026)
assert.equal(approach.length,29)
assert.deepEqual(mid.inbound,east.inbound.slice(0,21))
assert.deepEqual(west.inbound,east.inbound.slice(0,7))
const junctions = approach.slice(0,21)
assert.equal(junctions[6].node,324)
assert.equal(junctions[20].node,2713)
const expected = [west,east].map((row,i)=>{
  const [link,queue,charge] = i?[150,60,630]:[60,0,1260]
  const {node,dm,us} = approach[row.inbound.length-1]
  const dock = (564+link)*1e6+us
  const finish = dock+(queue+charge+link)*1e6+scan(row.outbound[0],node,6256).at(-1).us
  return {dock,finish,energy:4430500-(dm+800)*20}
})
assert.deepEqual(expected.map(x=>[x.dock,x.energy]),[[640351200,4369080],[899368800,4000000]])
assert.ok(expected[1].finish<expected[0].finish)

let trials=0, ranked=0, soleEast=0, soleWest=0, neither=0, missedUpdate=0
for (let received=575;received<=659;received++) for (const pause of [631199,631200,631201]) {
  const result = tryChange(s=>s.clearances[1].received=received,pause)
  trials++
  const j = junctions.findIndex(row=>row.us>=(received-564)*1e6)
  if (j<0) {
    assert.deepEqual(result,hold('no-update-before-connector'))
    missedUpdate++
    continue
  }
  const {dm,us} = junctions[j]
  const atUs = 564e6+us
  assert.deepEqual(result.update,{issue:570,case:'outage',roadReceived:570,
    feedReceived:575,clearedAt:received})
  assert.deepEqual(result.checkpoint,{atUs,resumeUs:atUs+pause,sections:j+1,
    traveledDm:dm,remainingMilliWh:4430500-20*dm,resumeMilliWh:4430500-20*dm})
  const [w,m,e] = result.alternatives
  const missed = j>=west.inbound.length
  const late = expected[1].dock+pause>900e6
  const both = !missed && !late
  if (both) ranked++
  if (missed && !late) soleEast++
  if (!missed && late) soleWest++
  if (missed && late) neither++
  assert.equal(result.selected,both?'Ost':null)
  assert.equal(result.reason,both?'separated':'too-few-continuations')
  assert.deepEqual(m,{stop:'Mitte',reason:'outage'})
  if (missed) assert.deepEqual(w,{stop:'West',reason:'missed-branch'})
  if (late) assert.deepEqual(e,{stop:'Ost',reason:'stale-at-dock',slackUs:-1})
  for (const [i,row] of [w,e].entries()) {
    if (i?late:missed) continue
    const {dock,finish,energy} = expected[i]
    assert.deepEqual(row,{stop:i?'Ost':'West',reason:both?(i?'selected':'later'):'unranked',
      dockUs:dock+pause,slackUs:900e6-dock-pause,atDockMilliWh:energy,
      arrivalUs:[finish+pause,finish+pause]})
  }
}
assert.deepEqual([trials,ranked,soleEast,soleWest,neither,missedUpdate],[255,12,156,6,78,3])

// Every possible whole-second start after the first clearance and before
// the second issue. A start too early loses West, too late loses Ost.
const starts = []
for (let start=503;start<570;start++) {
  const result = tryChange(s=>s.timing.queries=[start])
  const westPresent = start*1e6+junctions[6].us>=580e6
  const eastTimely = expected[1].dock+(start-564)*1e6+fixture.pauseUs<=900e6
  assert.equal(result.alternatives[0].reason==='missed-branch',!westPresent)
  assert.equal(result.alternatives[2].reason==='stale-at-dock',!eastTimely)
  assert.equal(result.selected,westPresent && eastTimely?'Ost':null)
  if (result.selected) starts.push(start)
}
assert.deepEqual(starts,[564])

// Starting over at the depot counts travel twice and hides a feasible stop.
const fresh = structuredClone(fixture.departure)
fresh.source.timing.queries=[580]
assert.equal(prepare(fresh).alternatives[2].reason,'stale-at-dock')
const exact = review(fixture)
assert.equal(exact.selected,'Ost')
assert.equal(tryChange((s,m,d)=>d.feedThroughUs--).alternatives[2].slackUs,-1)
assert.equal(tryChange((s,m,d)=>d.initialMilliWh--).alternatives[2].reason,'stale-at-dock')
assert.equal(tryChange((s,m,d)=>d.initialMilliWh++).alternatives[2].atDockMilliWh,4000001)
for (const debit of [1,100]) {
  const short = review({...fixture,pauseMilliWh:debit})
  assert.equal(short.selected,null)
  assert.equal(short.checkpoint.resumeMilliWh,4385080-debit)
  assert.deepEqual(short.alternatives[2],{stop:'Ost',reason:'reserve-before-charge',
    atDockMilliWh:4000000-debit})
  const compensated = review({...fixture,pauseMilliWh:debit,
    departure:{...fixture.departure,initialMilliWh:4430500+debit}})
  assert.equal(compensated.selected,'Ost')
  assert.deepEqual(compensated.alternatives,exact.alternatives)
}
assert.deepEqual(review({...fixture,pauseMilliWh:null}),hold('unknown-pause-energy'))
assert.deepEqual(review({...fixture,pauseMilliWh:385081}),hold('reserve-during-pause'))
assert.deepEqual(tryChange((s,m,d)=>d.roadThroughS=580),hold('expired-road'))
assert.deepEqual(tryChange((s,m,d)=>d.roadThroughS=581,648801),hold('expired-road'))
assert.equal(tryChange((s,m,d)=>d.roadThroughS=581,648800).checkpoint.resumeUs,581e6)

// Future conflicting items and withdrawals are invisible until the exact
// resume instant. When a comparison is withheld, no old paths or rows leak.
for (const [change,reason] of [
    [(s,m)=>m.push({...m[2],received:581,value:'closed'}),'conflicting-evidence'],
    [s=>s.clearances.push({...s.clearances[1],received:581,basis:'one-only'}),'conflicting-clearance'],
    [s=>s.withdrawnAtS['sim:catalog']=581,'missing-reference-permission'],
    [s=>s.withdrawnAtS['sim:one']=581,'missing-primary-permission'],
    [s=>s.withdrawnAtS['sim:two']=581,'withdrawn-basis'],
    [(s,m,d)=>d.roadWithdrawnAtS=581,'withdrawn-road']]) {
  assert.deepEqual(tryChange(change),exact)
  assert.deepEqual(tryChange(change,648800),hold(reason))
}
assert.deepEqual(tryChange((s,m)=>{
  m.push({...m[0],received:580,value:'silence'},...m)
  m.reverse()
  s.clearances.push(...s.clearances)
  s.clearances.reverse()
}),exact)
for (const i of [2,3])
  assert.equal(tryChange((s,m)=>m[i].received=581).alternatives[0].reason,'missed-branch')
assert.deepEqual(tryChange(s=>s.clearances.pop()),hold('no-update-before-connector'))
assert.deepEqual(tryChange((s,m)=>m[2].value='closed'),hold('road-changed'))
assert.deepEqual(tryChange(s=>{
  s.withdrawnAtS['sim:two']=570
  s.clearances[1].basis='one-only'
}),hold('source-basis-changed'))
const reduced = tryChange(s=>{
  s.withdrawnAtS['sim:two']=500
  s.energyKWh=30
  for (const c of s.clearances) { c.basis='one-only'; c.energyKWh=30 }
})
assert.equal(reduced.selected,'Ost')
assert.equal(reduced.alternatives[2].arrivalUs[0]-exact.alternatives[2].arrivalUs[0],270e6)
for (const [name,reason] of [['silence','upstream-missing-evidence'],['disruption','upstream-too-few-free']])
  assert.deepEqual(tryChange((s,m)=>m[3].value=s.clearances[1].case=name),hold(reason))
assert.equal(tryChange((s,m)=>m[3].value=s.clearances[1].case='holiday').selected,'Mitte')
for (const patch of [{pauseUs:-1},{pauseUs:0.1},{pauseUs:60000001},{extra:true},{synthetic:false},
    {pauseMilliWh:undefined},{pauseMilliWh:-1},{pauseMilliWh:0.5},{pauseUs:0,pauseMilliWh:1}])
  assert.throws(()=>review({...fixture,...patch}),RangeError)
assert.throws(()=>tryChange(s=>s.timing.schedule.push(600)),RangeError)
for (const args of [[],['--stdin']])
  assert.deepEqual(JSON.parse(execFileSync(process.execPath,[join(__dirname,'enroute-review.js'),...args],
    {input:JSON.stringify(fixture),encoding:'utf8',timeout:15000})),exact)
console.log({trials,ranked,soleEast,soleWest,neither,missedUpdate,starts})
