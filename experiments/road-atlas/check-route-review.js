'use strict'
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const { createHash } = require('node:crypto')
const { join } = require('node:path')
const { createReview } = require('./route-review.js')
const { roads,way } = require('./incident.js').loadStudy()
const fixture = require('./route-review.json')
const { prepare,verify } = createReview()

function request({age=524,name='holiday',closed=false,energyKWh=21,reduced=false,...change}={}) {
  const input = structuredClone(fixture)
  const {source} = input
  source.energyKWh = source.clearances[0].energyKWh = energyKWh
  source.timing.queries = [age]
  source.timing.messages[0].value = source.clearances[0].case = name
  source.timing.messages[1].value = closed?'closed':'open'
  if (reduced) {
    source.withdrawnAtS['sim:two'] = 500
    source.clearances[0].basis = 'one-only'
  }
  return {...input,...change}
}

const original = prepare(fixture)
const hold = reason => ({schema:fixture.schema,synthetic:true,selected:null,reason})
assert.equal(original.selected,'Mitte')
assert.deepEqual(verify(fixture,original),original)
assert.deepEqual(verify(fixture,null),hold('missing-review'))
for (const [change,winner] of [[{closed:true},'Ost'],[{from:5026},'Ost'],
    [{from:5026,to:2644},'Mitte'],[{initialMilliWh:17999999},'Mitte'],
    [{age:525},'Mitte'],[{roadThroughS:524},'Mitte'],[{feedThroughUs:899999999},'Mitte']]) {
  const fresh = request(change)
  const now = prepare(fresh)
  assert.equal(now.selected,winner)
  assert.deepEqual(verify(fresh,original),hold('changed-context'))
  assert.deepEqual(verify(fresh,now),now)
}

// An unchanged winner can conceal an entirely different road. Replacing
// the saved context alone cannot make the old open-road legs match.
const outage = request({name:'outage'})
const reroute = request({name:'outage',closed:true})
const open = prepare(outage), closed = prepare(reroute)
assert.equal(open.selected,'Ost')
assert.equal(closed.selected,'Ost')
const crosses = result => result.alternatives[2].inbound.some(i=>roads.edges[i][2]===way)
assert.ok(crosses(open) && !crosses(closed))
assert.equal(Math.round((closed.alternatives[2].arrivalS[0]-open.alternatives[2].arrivalS[0])*1e6),
  22346400)
assert.deepEqual(verify(reroute,open),hold('changed-context'))
assert.deepEqual(verify(reroute,{...open,context:closed.context}),hold('changed-comparison'))

// Neither a pending issue nor a fresh issue with identical observations
// can inherit an earlier review. A late prior issue is immaterial.
const next = request()
next.source.timing.schedule.push(524)
assert.deepEqual(verify(next,original),hold('awaiting-evidence'))
next.source.timing.messages.push(...next.source.timing.messages.map(m=>({...m,issued:524,received:524})))
assert.deepEqual(verify(next,original),hold('awaiting-clearance'))
next.source.clearances.push({...next.source.clearances[0],issued:524,received:524})
assert.deepEqual(verify(next,original),hold('changed-context'))
const replacement = prepare(next)
next.source.clearances.push({...next.source.clearances[0],basis:'one-only',received:524})
assert.deepEqual(verify(next,replacement),replacement)

// Equal arrivals can conceal a different issue delay. First receipt is
// stable under duplication, reordering and unseen future conflicts.
for (const i of [0,1,2]) {
  const input = request()
  const {timing,clearances} = input.source
  const message = i<2?timing.messages[i]:clearances[0]
  const stream = i<2?timing.messages:clearances
  stream.unshift({...message,received:510})
  const conflict = i<2?{value:i?'closed':'outage'}:{basis:'one-only'}
  stream.push({...message,...conflict,received:525})
  assert.deepEqual(verify(input,original),original)
  message.received++
  assert.deepEqual(prepare(input).alternatives,original.alternatives)
  assert.deepEqual(verify(input,original),hold('changed-context'))
  timing.queries=[525]
  assert.deepEqual(verify(input,original),hold(i<2?'conflicting-evidence':'conflicting-clearance'))
}
for (const change of [
    result=>result.selected='West',
    result=>result.alternatives.pop(),
    result=>result.alternatives[1].inbound.reverse(),
    result=>result.alternatives[1].outbound[1].pop(),
    result=>result.alternatives[1].connector.eachWayMeters++,
    result=>result.alternatives[0].arrivalS[0]++]) {
  const saved = structuredClone(original)
  change(saved)
  assert.deepEqual(verify(fixture,saved),hold('changed-comparison'))
}

for (const [key,reason] of [['sim:catalog','missing-reference-permission'],
    ['sim:one','missing-primary-permission'],['sim:two','withdrawn-basis']]) {
  const input = request()
  input.source.withdrawnAtS[key] = 525
  assert.deepEqual(verify(input,original),original)
  input.source.withdrawnAtS[key] = 524
  assert.deepEqual(verify(input,original),hold(reason))
}
for (const [change,reason] of [[{roadWithdrawnAtS:524},'withdrawn-road'],
    [{roadThroughS:523},'expired-road'],[{feedThroughUs:523999999},'expired-feed'],
    [{name:'silence'},'upstream-missing-evidence'],[{name:'disruption'},'upstream-too-few-free'],
    [{reduced:true},'upstream-overlap'],[{from:5026,reduced:true,energyKWh:30},'route-overlap']])
  assert.deepEqual(verify(request(change),original),hold(reason))

const boundary = request({age:542,closed:true,energyKWh:30,name:'outage',
  initialMilliWh:4430120,feedThroughUs:899715200})
const east = prepare(boundary)
assert.equal(east.selected,'Ost')
assert.equal(east.alternatives[2].ageAtDock,899.7152)
assert.equal(east.alternatives[2].atDockKWh,4)
for (const [key,reason] of [['initialMilliWh','reserve-before-charge'],['feedThroughUs','stale-at-dock']]) {
  const short = {...boundary,[key]:boundary[key]-1}
  assert.deepEqual(verify(short,east),hold('too-few-routes'))
  assert.deepEqual(prepare(short).alternatives[2],{stop:'Ost',reason})
}
const reduced = prepare(request({from:5026,reduced:true,energyKWh:30}))
assert.equal(reduced.reason,'route-overlap')
const [,middle,eastAtOrigin] = reduced.alternatives
assert.equal(Math.round((middle.arrivalS[1]-eastAtOrigin.arrivalS[0])*1e6),40552800)

// Independent shortest durations, one tick = 1/70,000 s. Dry Sunday until
// 06:00, positive directed speeds only. No frontier or route API calls.
const T = 70000
function reference(closed) {
  const arcs = []
  for (const [a,b,id,,,f,r,tags,meters] of roads.edges) {
    if (closed && id===way) continue
    for (const [u,v,base,dir] of [[a,b,f,'forward'],[b,a,r,'backward']]) {
      if (base<=0) continue
      const rule = tags['maxspeed:'+dir+':conditional'] ?? tags['maxspeed:conditional']
      if (rule==='30 @ (hgv AND maxweight>7.5)') continue
      const night = rule==='30 @ (22:00-06:00)'
      if (rule && !night) assert.match(rule,/^(50 @ wet|100 @ wet|30 @ \(Mo-Fr 07:00-(15|17|18):00\))$/)
      const ticks = Math.round(meters*10)*25200/(night?30:base)
      assert.ok(Number.isSafeInteger(ticks) && ticks>0)
      arcs.push([u,v,ticks])
    }
  }
  const times = new Map()
  return (a,b)=>{
    if (!times.has(a)) {
      const best = roads.nodes.map(()=>Infinity)
      best[a] = 0
      let changed = true
      while (changed) {
        changed = false
        for (const [u,v,t] of arcs) if (best[u]+t<best[v]) {
          best[v]=best[u]+t
          changed=true
        }
      }
      times.set(a,best)
    }
    return times.get(a)[b]
  }
}

// Holiday only. Independently charge each energy amount and compare every
// pair of arrival intervals. West has no uncertainty, Ost starts at node
// 5026 in two controls and still requires both synthetic access legs.
let trials=0, matched=0, overlaps=0
for (const closed of [false,true]) {
  const duration = reference(closed)
  for (const [from,to] of [[2644,6256],[5026,6256],[5026,2644]])
    for (const age of [523,524,542,543,564,565,625,626])
      for (const energyKWh of [21,30]) for (const reduced of [false,true]) {
        const options = []
        for (const [stop,node,link,wait,perKWh] of [
          ['West',324,60,0,60],['Mitte',2713,180,120,20],['Ost',5026,150,60,30]]) {
          const dock = (age+link)*T+duration(from,node)
          if (dock>900*T) continue
          const start = dock+(link+wait+perKWh*energyKWh)*T+duration(node,to)
          const end = start+(stop==='Mitte'?(reduced?129:65):0)*T
          assert.ok(end<21600*T)
          options.push({stop,start,end})
        }
        const row = prepare(request({from,to,closed,age,energyKWh,reduced}))
        const winners = options.filter(a=>options.every(b=>a===b || a.end<b.start))
        const reason = reduced && energyKWh===21?'upstream-overlap':
          options.length<2?'too-few-routes':!winners.length?'route-overlap':'separated'
        assert.equal(row.reason,reason)
        if (reason==='route-overlap') overlaps++
        if (reason==='separated') {
          assert.equal(row.selected,winners[0].stop)
          for (const option of options) {
            const pair = row.alternatives.find(a=>a.stop===option.stop).arrivalS
            assert.deepEqual(pair.map(t=>Math.round(t*T)),[option.start,option.end])
          }
          matched++
        } else if (reason==='upstream-overlap') assert.deepEqual(row,hold(reason))
        else {
          assert.equal(row.selected,null)
          assert.equal(row.alternatives.length,3)
          for (const alt of row.alternatives) {
            const option = options.find(o=>o.stop===alt.stop)
            assert.deepEqual(Object.keys(alt).sort(),option?['arrivalS','reason','stop']:['reason','stop'])
            if (option) assert.deepEqual(alt.arrivalS.map(t=>Math.round(t*T)),[option.start,option.end])
            else assert.equal(alt.reason,'stale-at-dock')
          }
        }
        trials++
      }
}
assert.ok(matched && overlaps)
for (const patch of [{from:1},{to:2644},{initialMilliWh:30000001},{roadThroughS:0.1},
    {feedThroughUs:900000001},{roadWithdrawnAtS:-1},{extra:true},{synthetic:false},{source:null}])
  assert.throws(()=>verify({...fixture,...patch},original),RangeError)

const cli = (file,args=[],input) => execFileSync(process.execPath,[join(__dirname,file),...args],
  {input:JSON.stringify(input),encoding:'utf8',timeout:15000})
const reviewed = JSON.parse(cli('route-review.js',['--prepare'],fixture))
assert.deepEqual(reviewed,original)
assert.deepEqual(JSON.parse(cli('route-review.js',['--verify'],{request:fixture,reviewed})),original)
assert.deepEqual(JSON.parse(cli('route-review.js',['--verify'],{request:request({closed:true}),reviewed})),
  hold('changed-context'))
assert.equal(createHash('sha256').update(cli('source-clearance.js')).digest('hex'),
  '21a36f1e981c27550bcabf956e235f54ee2a8df219568fe05baecad9ceb44f95')
console.log({trials,matched,overlaps})
