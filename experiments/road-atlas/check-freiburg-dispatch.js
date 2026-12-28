'use strict'
const assert = require('node:assert/strict')
const {spawnSync} = require('node:child_process')
const {create,save,example,report} = require('./freiburg-dispatch')
const previous = require('./freiburg-buffer').create()
const run = create()

// A was withdrawn, but the reply has not arrived. Prior history alone
// still supports a time. The independent issue number closes this gap.
const gap = example('luecke')
assert.equal(previous({synthetic:true,releaseUs:gap.releaseUs,deadlineUs:gap.deadlineUs,
  events:gap.events}).buffered.frames[0].selected,'A')
assert.equal(run(gap).checks.A,'missing')
for (const [mode,why] of Object.entries({offline:'offline',widerruf:'withheld',alt:'missing',
  luecke:'missing',spaet:'missing',kurz:'short',streit:'conflict'})) {
  const x = example(mode)
  const result = run(x)
  assert.equal(result.checks.A,why)
  assert.equal(result.selected,null)
  assert.equal(result.finishUs,null)
  assert.doesNotMatch(report(result),/Modellvorschlag|Ziel bei/)
  assert.doesNotMatch(JSON.stringify(result),/throughUs|issuedUs|receivedUs|3412800|102639600|8000000/)
}
const offline = example('offline')
assert.deepEqual(run(offline),run({...offline,events:[]}))
assert.deepEqual(run(example('neu')),run(example('genau')))
assert.equal(run(example('neu')).finishUs,8000000)
assert.equal(run(example('wechsel')).finishUs,8864000)
assert.equal(run(example('wechsel')).selected,'B')

// A newer retained sheet or a newer known reply can independently
// expose a regressed witness. An old timestamp holds both entrances.
const restored = example('alt')
restored.witness.A = 3412800
const newer = save({atUs:3900000,A:3900000,B:3412800})
assert.equal(run(restored,newer).checks.A,'stale')
assert.equal(run({...example('neu'),witness:restored.witness}).checks.A,'stale')
const stale = example('wechsel')
stale.witness.atUs--
assert.deepEqual(run(stale).checks,{A:'stale',B:'stale'})
assert.equal(run(stale).finishUs,null)
assert.throws(()=>run(example('wechsel'),save()),RangeError)
assert.throws(()=>run(gap,save({atUs:4100000,A:4000000,B:3412800})),RangeError)

// Independent schedule. The already certified forward sections have
// constant costs. Derive time from raw lengths and permitted speeds.
const {edges} = require('./check-holdouts').snapshot('freiburg')
function cost(i) {
  const [,,,,,speed,,tags,m] = edges[i]
  assert.deepEqual(tags,{})
  return m*3600000/speed
}
const direct = cost(432), other = cost(263)+cost(694)
assert.deepEqual([direct,other],[3756000,4620000])
let cases = 0
for (const t of [3899999,3900000,3999999,4000000,4099999,4100000,4199999,4200000,4243999,4244000,4244001])
  for (const arrived of [4000000,4100000,4200000,4244000,4244001])
    for (const end of [7999999,8000000,9000000])
      for (const deadline of [8000000,8863999,8864000,9000000])
        for (const withB of [false,true]) {
          const x = example('neu')
          x.releaseUs = t
          x.deadlineUs = deadline
          x.witness = {atUs:t,A:t<3900000?3412800:t<4000000?3900000:4000000,
            B:withB && t>=4200000?4200000:3412800}
          Object.assign(x.events.at(-1),{receivedUs:arrived,throughUs:end})
          if (withB) x.events.push(example('wechsel').events.at(-1))
          // No event selection algorithm here. Compare to the direct
          // intervals where a replacement can support each arrival.
          const a = t+direct<=deadline && (t<3900000 || t>=arrived && t+direct<=end)
          const b = withB && t>=4200000 && t+other<=Math.min(deadline,8864000)
          const result = run(x)
          assert.deepEqual([result.selected,result.finishUs],
            a?['A',t+direct]:b?['B',t+other]:[null,null])
          const past = x.events.filter(e=>e.receivedUs<=t)
          assert.deepEqual(result,run({...x,events:[...past,...past].reverse()}))
          cases++
        }

// The disk format is canonical. No earlier choice or free-form metadata
// can return through a malformed file, duplicate field or fee record.
function cli(args,input) {
  return spawnSync(process.execPath,[require.resolve('./freiburg-dispatch'),...args],{input,encoding:'utf8'})
}
const text = cli(['--save']).stdout
assert.equal(text,save())
assert.doesNotMatch(text,/finishUs|selected|throughUs|open|withheld|fee/)
for (const bad of [text.trim(),text+'x',text.replace('"A":','"A":0,"A":'),
  text.replace('397','398'),text.replace('"job":','"fee":1,"job":'),text.replace('8000000','9000000')])
  assert.throws(()=>run(example('neu'),bad),RangeError)
for (const patch of [{fee:1},{witness:{...restored.witness,paid:true}},{synthetic:1},
  {events:[{...restored.events[0],price:0}]},{witness:{atUs:4244000,A:4244001,B:0}}])
  assert.throws(()=>run({...example('neu'),...patch}),RangeError)
const invalid = cli(['--open','neu'],text+'private')
assert.equal(invalid.status,1)
assert.equal(invalid.stdout,'')
assert.doesNotMatch(invalid.stderr,/private/)
assert.equal(cli(['--open'],text).stdout,report(run(offline))+'\n')
assert.equal(cli(['--open','neu'],text).stdout,report(run(example('neu')))+'\n')
assert.match(cli(['--open','wechsel'],cli(['--save','9']).stdout).stdout,/Modellvorschlag B/)
console.log({cases,arrivalA:run(example('neu')).finishUs,arrivalB:run(example('wechsel')).finishUs})
