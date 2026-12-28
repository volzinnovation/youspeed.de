'use strict'
const assert = require('node:assert/strict')
const {enumerate} = require('./path-reference')
const {sample,snapshot} = require('./check-holdouts')
const {exercise,messages,report} = require('./freiburg-return')
const de = snapshot('freiburg')
const {data:local,ids} = sample(de).find(s=>s.i===759)
const run = exercise()
const way = {A:145404230,B:439494237}

// Relax every positive base direction at the fastest of base and
// any tagged cap. Even a split interval may compete here. Each edge
// costs an integer number of microseconds on the pinned length grid.
function duration(dm,speed) {
  const us = dm*360000/speed
  assert.ok(Number.isSafeInteger(us) && us>0)
  return us
}
function optimistic(entrance) {
  const cost = de.nodes.map(()=>Infinity)
  cost[562] = 0
  for (let round=0;round<cost.length;round++) {
    let changed = false
    for (const [a,b,id,,,f,r,tags,m] of de.edges) {
      for (const [u,v,base] of [[a,b,f],[b,a,r]]) {
        if (base<=0 || v===562 && id!==entrance) continue
        for (const tag of Object.values(tags)) assert.match(tag,/^30 @ /)
        const speed = Object.keys(tags).length ? Math.max(base,30) : base
        const candidate = cost[v]+duration(m*10,speed)
        if (candidate<cost[u]) {
          changed = true
          cost[u] = candidate
        }
      }
    }
    if (!changed) return cost
  }
  assert.fail('Relaxation did not converge')
}
const lower = {A:optimistic(way.A),B:optimistic(way.B)}
assert.deepEqual([675,397,398].map(n=>[lower.A[n],lower.B[n]]),
  [[5548800,6412800],[3756000,4620000],[99226800,3000000]])

// Every returned larger path attains its optimistic bound using
// unconditional sections only. Check direction, length and clock
// directly against raw rows, including the already traveled prefix.
function trace(node,sections) {
  let dm = 0, us = 0
  for (const i of sections) {
    const [a,b,,,,f,r,tags,m] = de.edges[i]
    assert.ok(a===node || b===node)
    const base = a===node?f:r
    assert.ok(base>0)
    assert.deepEqual(tags,{})
    dm += m*10
    us += duration(m*10,base)
    node = a===node ? b : a
  }
  return {node,dm,us}
}

const fork = 1792800, next = 3412800, bound = 102639600
const known = new Map()
for (const node of [675,397,398]) {
  const at = node===675?0:node===397?fork:next
  const paths = enumerate(local,ids.indexOf(node),ids.indexOf(562),
    {day:0,start:79197,wet:false,flip:null,closedWays:new Set()},at/1e6)
  known.set(node,paths)
}
const certified = new Set()
function verify(result) {
  for (const f of result.frames) {
    assert.deepEqual(trace(675,f.traveled),{node:f.node,dm:f.distanceDm,us:f.atUs})
    for (const r of f.region.alternatives) {
      assert.equal(r.way,way[r.name])
      if (r.reason) {
        for (const k of ['finishUs','distanceDm','first','sections']) assert.ok(!(k in r))
        if (r.reason==='short') assert.equal(r.shortByUs,f.atUs+lower[r.name][f.node]-r.throughUs)
        continue
      }
      assert.equal(de.edges[r.sections.at(-1)][2],r.way)
      const us = lower[r.name][f.node]
      assert.deepEqual(trace(f.node,r.sections),{node:562,dm:r.distanceDm,us})
      assert.equal(f.atUs+us,r.finishUs)
      certified.add(f.node+r.name)
      assert.ok(r.finishUs<=r.throughUs)
      assert.deepEqual(trace(f.node,r.sections.slice(0,1)),
        {node:r.first.to,dm:r.first.distanceDm,us:r.first.exitUs-f.atUs})
    }
    for (const r of f.local.alternatives) {
      const best = known.get(f.node).find(p=>local.edges[p.sections.at(-1)][2]===way[r.name])
      if (!best) {
        if (r.throughUs>=f.atUs) assert.equal(r.reason,'outside')
        assert.ok(!r.sections)
      } else if (r.throughUs>=f.atUs) {
        const finishUs = f.atUs+Math.round(best.seconds*1e6)
        if (r.throughUs<finishUs) assert.equal(r.shortByUs,finishUs-r.throughUs)
        else {
          assert.deepEqual(r.sections,best.sections)
          assert.equal(r.finishUs,finishUs)
        }
      }
    }
  }
}

const exact = run(messages(bound))
verify(exact)
assert.deepEqual(exact.frames.map(f=>[f.region.selected,f.local.selected,f.change]),
  [['A','A','start'],['B','B','replace'],['A',null,'replace']])
const loop = exact.frames.at(-1).region.alternatives[0]
assert.equal(loop.sections.length,48)
assert.equal(loop.distanceDm,13793)
assert.equal(loop.finishUs,bound)
assert.deepEqual(loop.sections.slice(-2),[592,432])
assert.match(report(exact),/Letzter Stand · A · Ziel bei 102,639600 s/)
const withdrawn = run(messages(bound-1))
assert.deepEqual(withdrawn.frames.slice(0,2),exact.frames.slice(0,2))
assert.deepEqual(withdrawn.decision,{atUs:next,selected:null,finishUs:null})
assert.match(report(withdrawn),/0,000001 s vor der Ankunft/)
assert.match(report(run(messages(bound,fork+1))),/letzte Abzweigung/)

// Distinct message orders around both nodes and through both possible
// arrival horizons. The oracle uses the last available turn, not the
// software's event classifier. No old version can undo a newer issue.
let histories = 0
for (const received of [1600000,fork-1,fork,fork+1,next-1,next,next+1,5548799]) {
  for (const end of [3000000,next-1,next,5548799,5548800,bound-1,bound,bound+1,180000000]) {
    const events = messages(end,received)
    const result = run(events)
    verify(result)
    const {frames,decision} = result
    assert.equal(frames[0].interruption?.atUs??null,received<fork?received:null)
    if (received<=fork) {
      assert.equal(frames[1].region.selected,'B')
      assert.equal(frames[2].node,398)
      assert.deepEqual(decision,end<bound ? {atUs:next,selected:null,finishUs:null} :
        {atUs:next,selected:'A',finishUs:bound})
    } else {
      assert.equal(frames.length,2)
      assert.equal(frames[1].region.selected,'A')
      const lost = received<next || end<5548800
      assert.deepEqual(decision,lost ? {atUs:Math.min(received,next),selected:null,finishUs:null} :
        {atUs:fork,selected:'A',finishUs:5548800})
    }
    assert.deepEqual(run([...events,...events].reverse()).frames,frames)
    histories+=2
  }
}
const events = messages(bound)
const stillB = run(events.slice(0,-1))
verify(stillB)
assert.deepEqual(stillB.decision,{atUs:next,selected:'B',finishUs:6412800})
assert.deepEqual([...certified].sort(),['397A','397B','398A','398B','675A','675B'])
assert.equal(run([]).frames[0].change,'none')
assert.equal(run(events.slice(1)).frames[0].region.selected,'B')
const conflict = run([...events,{...events[4],throughUs:null}])
assert.equal(conflict.frames.at(-1).region.alternatives[0].reason,'conflict')
assert.equal(conflict.decision.selected,null)
const later = run(events.map((e,i)=>i===4?{...e,receivedUs:next+1}:e))
assert.equal(later.decision.selected,null)
assert.equal(later.frames.at(-1).region.alternatives[0].reason,'withdrawn')
const staleB = run(events.map((e,i)=>i===1?{...e,throughUs:6412799}:e))
assert.deepEqual(staleB.decision,{atUs:fork,selected:null,finishUs:null})
assert.equal(staleB.frames[1].region.alternatives[1].shortByUs,1)
for (const patch of [{way:'Kronenstraße'},{way:99},{receivedUs:fork+0.5},
  {throughUs:1},{receivedUs:1},{unknown:1},{issuedUs:NaN}])
  assert.throws(()=>run([{...events[4],...patch}]),RangeError)
console.log({histories,certified:certified.size,sections:loop.sections.length,finishUs:bound,localPaths:[...known.values()].flat().length})
