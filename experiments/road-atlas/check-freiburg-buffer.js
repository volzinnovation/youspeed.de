'use strict'
const assert = require('node:assert/strict')
const {create,fixture,report,lapse:example} = require('./freiburg-buffer')
const {snapshot} = require('./check-holdouts')
const {exercise,messages} = require('./freiburg-return')
const run = create()

// Read the three small moves and the independently certified return path
// from unconditional rows in the forward direction. Integer microseconds.
const de = snapshot('freiburg')
function trace(from,to,ids) {
  let total = 0, current = from
  for (const id of ids) {
    const [u,v,,,,speed,,tags,m] = de.edges[id]
    assert.equal(current,u)
    assert.deepEqual(tags,{})
    const us = m*10*360000/speed
    assert.ok(us>0 && Number.isSafeInteger(us))
    total+=us
    current=v
  }
  assert.equal(current,to)
  return total
}
const direct = trace(397,562,[432])
const fork = trace(675,397,[592]), cross = trace(397,398,[263])
const second = fork+cross
const other = second+trace(398,562,[694])
const previous = exercise()(messages(120000000))
const loop = second+trace(398,562,previous.frames.at(-1).region.alternatives[0].sections)
assert.deepEqual([direct,fork,second,other,loop],[3756000,1792800,3412800,6412800,102639600])
const last = 8000000-direct
const standard = run(fixture())
assert.equal(standard.immediate.decision.reason,'deadline')
assert.equal(standard.buffered.decision.finishUs,7168800)
assert.match(report(standard),/Ziel bei 7,168800/)
assert.deepEqual(run(fixture(831200,last)).surviving,
  [{firstUs:last,lastUs:last,depart:'A',finish:'A'}])
assert.deepEqual(run(fixture(831201,last+1)).surviving,[])

function revoke(entrance,time) {
  return {entrance,issuedUs:time,receivedUs:time,state:'withheld',throughUs:null}
}

// Closed form for the shared challenge. B's original coverage admits
// only the first instant. At 398 it must change to A with zero delay.
// Direct A needs the new response and must finish before any revocation.
let cases = 0
for (const delay of [0,1,831199,831200,831201,1000000,null])
  for (const deadline of [other-1,other,7168799,7168800,8000000,loop-1,loop,180000000])
    for (const end of delay===null?[null]:[second,7168799,7168800,7999999,loop-1,loop,180000000])
      for (const stop of [second+1,7168800,7168801,8000000,loop,loop+1,Infinity]) {
        const input = fixture(delay??0,second+(delay??0),deadline)
        if (delay===null) input.events.pop()
        else input.events.at(-1).throughUs=end
        if (stop!==Infinity) input.events.push(revoke('A',stop))
        const observed = run(input)
        const windows = []
        const horizon = Math.min(end??0,deadline,stop-1)
        if (delay===0 && horizon>=loop)
          windows.push({firstUs:fork,lastUs:fork,depart:'B',finish:'A'})
        const firstUs = second+(delay??0), lastUs = Math.min(17928000,horizon-direct)
        const ok = delay!==null && firstUs<=lastUs
        if (ok) windows.push({firstUs,lastUs,depart:'A',finish:'A'})
        assert.deepEqual(observed.surviving,windows)
        assert.equal(observed.immediate.decision.finishUs,delay===0 && horizon>=loop?loop:null)
        assert.equal(observed.buffered.decision.finishUs,ok?firstUs+direct:null)
        for (const trip of [observed.immediate,observed.buffered]) {
          for (const frame of trip.frames) for (const a of frame.alternatives) {
            if (a.reason!=='ready') assert.equal(a.finishUs,null)
          }
        }
        cases++
      }

// A lapse followed by an equal-looking restoration cannot retrospectively
// clear a committed estimate. A fresh decision at the later time can.
const lapse = fixture()
const restored = {...lapse.events.at(-1),issuedUs:4100000,receivedUs:4100000}
lapse.events.push(revoke('A',4000000),restored)
assert.deepEqual(example(),lapse)
const held = run(lapse)
assert.deepEqual(held.buffered.decision,
  {atUs:4000000,selected:null,finishUs:null,reason:'interrupted'})
assert.deepEqual(held.surviving,[{firstUs:4100000,lastUs:last,depart:'A',finish:'A'}])
assert.equal(run({...lapse,releaseUs:4100000}).buffered.decision.finishUs,7856000)
assert.deepEqual(run({...lapse,events:[...lapse.events,...lapse.events].reverse()}),held)

// Same-issue conflicting copies never win by delivery order.
const conflict = fixture()
conflict.events.push(revoke('A',second))
const no = run(conflict)
assert.equal(no.buffered.frames[0].alternatives[0].reason,'conflict')
assert.equal(no.buffered.decision.selected,null)
assert.deepEqual(run({...conflict,events:conflict.events.reverse()}),no)

// Withdrawal just before, at and just after the second node. A premature
// loss can resume at the next node but leaves a visible gap. A late one
// invalidates B on its last section and cannot change the prior turn.
for (const delta of [-1,0,1]) {
  const x = fixture(0,second,loop)
  x.events[3] = revoke('B',second+delta)
  const {immediate,surviving} = run(x)
  assert.equal(Boolean(immediate.frames[0].interruption),delta<0)
  assert.equal(immediate.frames[1].selected,delta<=0?'A':'B')
  assert.equal(immediate.decision.finishUs,delta<=0?loop:null)
  assert.equal(surviving.some(w=>w.depart==='B'),delta===0)
}

// Compare every release in a short two-entrance race using raw times.
// After the last horizon neither entrance can ever become usable.
const short = fixture(0,fork,8000000)
short.events = [
  {...short.events[1],throughUs:other+40},
  {...short.events[0],throughUs:fork+direct+12},
  {...restored,issuedUs:fork+25,receivedUs:fork+30,throughUs:fork+direct+56}
]
const observed = run(short).surviving
assert.equal(observed.at(-1).lastUs,fork+56)
for (let i=0;i<60;i++) {
  const firstUs = fork+i
  const w = observed.find(w=>w.firstUs<=firstUs && firstUs<=w.lastUs)
  const expected = i<=12 || i>=30 && i<=56?'A':i<=40?'B':null
  assert.equal(w?.depart??null,expected)
  const trip = run({...short,releaseUs:firstUs}).buffered
  assert.equal(trip.decision.selected,expected)
  assert.equal(trip.decision.finishUs,expected==='A'?firstUs+direct:expected==='B'?other+i:null)
}

for (const patch of [{events:null},{releaseUs:fork-1},{deadlineUs:true},{synthetic:1},{tenant:'synthetic'}])
  assert.throws(()=>run({...fixture(),...patch}),RangeError)
for (const patch of [{delivered:true},{state:'withheld'},{throughUs:1},{receivedUs:1},
  {entrance:'Kronenstraße'},{entrance:['A']},{issuedUs:0.5},{throughUs:null}])
  assert.throws(()=>run({...fixture(),events:[{...restored,...patch}]}),RangeError)
assert.equal(run({...fixture(),events:[]}).buffered.decision.reason,'unsupported')
assert.equal(cases,2408)
console.log({cases,adjacentReleases:60,last,delayLimit:last-second})
