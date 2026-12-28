'use strict'
const assert = require('node:assert/strict')
const { createReplay, ordered } = require('./incident.js')
const fixture = require('./incident.json')
const replay = createReplay()
const expected = replay(fixture)
const [base,silent,blocked,detour] = expected.history
assert.deepEqual(expected.history.map(x => x.selected), ['Mitte',null,null,'Ost'])
assert.equal(base.usesBridge,true)
assert.equal(silent.reason,'missing_evidence')
assert.equal(blocked.reason,'missing_evidence')
assert.equal(blocked.closed,true)
assert.equal(detour.reasons.Mitte,'outage')
assert.equal(detour.usesBridge,false)
assert.equal(expected.openControl.selected,'Ost')
assert.equal(expected.openControl.usesBridge,true)
assert.equal(expected.openControl.age,detour.age)
assert.notDeepEqual(detour.sections, expected.openControl.sections)
assert.ok(Math.abs(expected.nominalDelayS-22.3464)<1e-7)
assert.ok(Math.abs(detour.fromOriginS[0]-1696.6392)<1e-7)
assert.ok(Math.abs(detour.travelS[0]-1546.6392)<1e-7)

function* permutations(xs) {
  if (!xs.length) yield []
  for (const x of xs) for (const rest of permutations(xs.filter(y => x!==y))) yield [x,...rest]
}
let checked = 0
for (const events of permutations(fixture.events)) {
  const extras = events.map(e => ({value:e.value, kind:e.kind, seq:e.seq, age:e.age}))
  assert.deepEqual(replay({...fixture,events:[...events,...extras]}), expected)
  checked++
}
assert.equal(checked,24)
const variant = values => ({...fixture, events:[...fixture.events.slice(0,3),
  {...fixture.events[3],...values}]})
for (const [value,reason] of [['silence','missing_evidence'],['disruption','too_few_free']]) {
  const result = replay(variant({value}))
  assert.equal(result.history.at(-1).reason,reason)
  assert.equal(result.nominalDelayS,null)
}
assert.equal(replay(variant({age:901})).history.at(-1).reason,'stale-at-start')
const reopened = replay({...fixture,events:[...fixture.events,
  {seq:5,age:151,kind:'bridge',value:'open'}]})
assert.equal(reopened.history.at(-1).usesBridge,true)
assert.equal(reopened.openControl,null)
for (const change of [{age:119},{age:1.5},{age:86400},{seq:5},{kind:'other'},
  {seq:'4'},{value:'constructor'},{value:'closed'},{extra:true},{value:null}])
  assert.throws(() => ordered(variant(change)),RangeError)
for (const input of [{...fixture,synthetic:1},{...fixture,events:[]},
    {...fixture,events:[...fixture.events,{...fixture.events[2],value:'open'}]},
    {...fixture,events:new Array(65).fill(fixture.events[0])},null])
  assert.throws(() => ordered(input),RangeError)
console.log(checked,'redeliveries, independent closure control, stale and invalid histories passed')
