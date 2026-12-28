'use strict'
const assert = require('node:assert/strict')
const { readFileSync } = require('node:fs')
const { join } = require('node:path')
const { execFileSync } = require('node:child_process')
const { createHash } = require('node:crypto')
const { createTimingReplay, validate } = require('./incident-timing.js')
const fixture = require('./incident-timing.json')
const replay = createTimingReplay()
const result = replay(fixture)
const at = age => result.history.find(x => x.age === age)
const close = (x,y) => assert.ok(Math.abs(x-y) < 1e-8, x + ' vs ' + y)
const alt = (x,stop) => x.alternatives.find(a => a.stop === stop)

assert.equal(result.asOf,'2026-12-26T23:00:00+00:00')
assert.equal(result.fictionalBridgeWay,4818690)
assert.equal(at(499).reason,'before-first-issue')
assert.equal(at(522).selected,'Mitte')
assert.deepEqual(at(524).waiting,['road'])
assert.equal(at(524).selected,null)
assert.deepEqual(at(524).discardedCarryForward,{wouldSelect:'Mitte',usesBridge:true})
assert.equal(at(528).road.delayS,5)
assert.equal(at(528).selected,'Ost')
assert.equal(at(528).usesBridge,false)
assert.equal(alt(at(528),'Mitte').reason,'stale-at-dock')
assert.equal(at(542).selected,'Ost')
assert.equal(at(543).reason,'too-few-routes')
assert.equal(at(561).selected,null)
assert.equal(at(562).road.delayS,12)
assert.equal(at(562).selected,'Ost')
assert.equal(at(562).usesBridge,true)
assert.deepEqual(at(564).waiting,['feed'])
assert.equal(at(564).discardedCarryForward.wouldSelect,'Ost')
assert.equal(at(565).discardedCarryForward.wouldSelect,null)
assert.equal(at(566).reason,'missing_evidence')
assert.equal(at(566).feed.delayS,3)
assert.equal(at(621).road.issued,620) // Late closure from issue 546 cannot undo reopening.
assert.equal(at(625).selected,'Mitte')
assert.equal(at(626).selected,null)
assert.equal(at(901).reason,'stale-at-start')

// No decision can depend on a message that has not been delivered.
for (const row of result.history) {
  const messages = fixture.messages.filter(m => m.received <= row.age)
  assert.deepEqual(replay({...fixture,queries:[row.age],messages}).history[0],row)
  if (row.selected !== null) {
    for (const channel of [row.feed,row.road]) {
      assert.equal(channel.issued,row.expected)
      assert.ok(channel.firstReceived <= row.age)
      assert.equal(channel.conflictedAt,null)
    }
  }
  if (row.waiting) assert.ok(!row.alternatives && !row.selected)
}
const redelivered = fixture.messages.map(m => ({...m,received:m.received+1}))
assert.deepEqual(replay({...fixture,messages:[...redelivered,...fixture.messages].reverse()}),result)
const conflicting = {issued:500,received:522,source:'road',value:'closed'}
const collision = replay({...fixture,messages:[conflicting,...fixture.messages]}).history
assert.deepEqual(collision[1],at(500))
assert.equal(collision[2].reason,'conflicting-evidence')
assert.equal(collision[2].road.conflictedAt,522)
assert.deepEqual(collision.find(x => x.age === 528),at(528))
const absent = replay({...fixture,messages:[]}).history[1]
assert.deepEqual(absent.waiting,['feed','road'])
assert.equal(absent.selected,null)
const bothLate = replay({...fixture,queries:[523],
  messages:fixture.messages.filter(m => m.issued === 500)}).history[0]
assert.deepEqual(bothLate.waiting,['feed','road'])
assert.equal(bothLate.discardedCarryForward.wouldSelect,'Mitte')
assert.equal(bothLate.selected,null)
const missingRoad = replay({...fixture,queries:[500],
  messages:fixture.messages.filter(m => m.source === 'feed')}).history[0]
assert.equal(missingRoad.road,null)
assert.equal(missingRoad.selected,null)
assert.ok(!missingRoad.discardedCarryForward)

// Independent inbound check for this snapshot, on a dry Sunday within 30 minutes of midnight.
// Read directed distances directly. Compute exact ticks by repeated full-edge relaxation.
// No graph, journey, fleet, connector or activity functions are used for these costs.
const roads = JSON.parse(readFileSync(join(__dirname,'karlsruhe.js'),'utf8').trim()
  .replace(/^const region = /,'').replace(/;$/,''))
const ticks = 70000
function inbound(closed) {
  const arcs = []
  for (const [a,b,way,,,forward,backward,tags,meters] of roads.edges) {
    if (closed && way === 4818690) continue
    for (const [from,to,base,dir] of [[a,b,forward,'forward'],[b,a,backward,'backward']]) {
      if (base <= 0) continue
      const condition = tags['maxspeed:'+dir+':conditional'] ?? tags['maxspeed:conditional']
      if (condition === '30 @ (hgv AND maxweight>7.5)') continue // unresolved in the strict graph
      const night = condition === '30 @ (22:00-06:00)'
      if (condition && !night) {
        assert.match(condition,/^(50 @ wet|100 @ wet|30 @ \(Mo-Fr 07:00-(15|17|18):00\))$/)
      }
      const speed = night ? 30 : base
      close(meters * 10,Math.round(meters * 10))
      const time = Math.round(meters * 10) * 25200 / speed
      assert.ok(Number.isSafeInteger(time) && time > 0)
      arcs.push([from,to,time])
    }
  }
  const best = Array(roads.nodes.length).fill(Infinity)
  best[2644] = 0
  let changed = true
  while (changed) {
    changed = false
    for (const [from,to,time] of arcs) {
      const total = best[from] + time
      if (total <= 900*ticks && total < best[to]) {
        best[to] = total
        changed = true
      }
    }
  }
  return {West:best[324]+60*ticks,Mitte:best[2713]+180*ticks,Ost:best[5026]+150*ticks}
}

function pair(age, value, closed) {
  const input = {...fixture,schedule:[age],queries:[age],messages:[
    {issued:age,received:age,source:'road',value:closed?'closed':'open'},
    {issued:age,received:age,source:'feed',value}
  ]}
  return replay(input).history[0]
}
const controls = []
for (const closed of [false,true]) {
  const reference = inbound(closed)
  for (const [feed,stop] of [['holiday','Mitte'],['outage','Ost']]) {
    const last = Math.floor((900*ticks-reference[stop])/ticks)
    const before = pair(last,feed,closed)
    const after = pair(last+1,feed,closed)
    close(alt(before,stop).ageAtDock,last+reference[stop]/ticks)
    close(alt(after,stop).ageAtDock,last+1+reference[stop]/ticks)
    assert.equal(before.selected,stop)
    assert.equal(alt(after,stop).reason,'stale-at-dock')
    controls.push([closed,stop,last])
  }
}
assert.deepEqual(controls,[[false,'Mitte',625],[false,'Ost',564],[true,'Mitte',523],[true,'Ost',542]])

// Matched evidence at identical ages isolates closure and silence from arrival delay.
assert.equal(pair(524,'holiday',false).selected,'Mitte')
const closed = pair(524,'holiday',true)
assert.equal(closed.selected,'Ost')
close(alt(closed,'Mitte').ageAtDock,900.4016)
assert.equal(pair(564,'outage',false).selected,'Ost')
assert.equal(pair(564,'silence',false).reason,'missing_evidence')
assert.equal(pair(564,'outage',true).selected,null)
assert.equal(pair(565,'outage',false).selected,null)
close(alt(at(625),'Mitte').ageAtDock,899.9968)

// Isolate each delay from later updates. Check the last instant before delivery and
// the decision at receipt. A release always ages from midnight, never from delivery.
let delayCases = 0
for (const closing of [true,false]) {
  const issued = closing ? 523 : 550
  const feed = closing ? 'holiday' : 'outage'
  for (let delay = 0; delay <= 24; delay++) {
    const received = issued + delay
    const input = {...fixture,schedule:[500,issued],queries:[received-1,received],messages:[
      {source:'feed',issued:500,received:500,value:feed},
      {source:'road',issued:500,received:500,value:closing ? 'open' : 'closed'},
      {source:'feed',issued,received:issued,value:feed},
      {source:'road',issued,received,value:closing ? 'closed' : 'open'}
    ]}
    const [prior,arrived] = replay(input).history
    if (delay > 0) {
      assert.equal(prior.selected,null)
      assert.deepEqual(prior.waiting,['road'])
    }
    const expected = closing ? (delay === 0 ? 'Mitte' : delay <= 19 ? 'Ost' : null)
      : delay <= 14 ? 'Ost' : null
    assert.equal(arrived.selected,expected)
    assert.equal(arrived.road.delayS,delay)
    assert.equal(arrived.reason,expected ? 'separated' : 'too-few-routes')
    delayCases++
  }
}
assert.equal(delayCases,50)

for (const patch of [{schema:'road-incident/1'},{extra:1},{synthetic:1},{schedule:[]},
    {schedule:[0,0]},{queries:[5,4]},{queries:[86400]},{queries:[-1]},{queries:[0.5]},
    {queries:Array(3)},{messages:null},{messages:Array(257).fill(fixture.messages[0])}])
  assert.throws(() => validate({...fixture,...patch}),RangeError)
for (const patch of [{issued:501},{received:499},{received:500.1},{received:'500'},
    {source:'other'},{value:'constructor'},{value:'open'},{extra:1}])
  assert.throws(() => validate({...fixture,messages:[{...fixture.messages[0],...patch}]}),RangeError)

const run = (file,args=[],input) => execFileSync(process.execPath,[join(__dirname,file),...args],
  {input,encoding:'utf8',timeout:15000})
assert.deepEqual(JSON.parse(run('incident-timing.js',['--stdin'],JSON.stringify(fixture))),result)
assert.deepEqual(JSON.parse(run('incident-timing.js')),result)
assert.equal(createHash('sha256').update(run('incident.js')).digest('hex'),
  'f2130c2ec052af1e6290ff1924900176af407d41d2f942fd974f0f637a7ea369')
console.log(result.history.length,'delivery prefixes,',delayCases,
  'road delays, four independent dock boundaries and legacy bytes passed')
