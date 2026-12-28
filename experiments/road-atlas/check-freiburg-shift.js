'use strict'
const assert = require('node:assert/strict')
const {create,snapshot,exercise,report} = require('./freiburg-shift')
const {save} = require('./freiburg-dispatch')
const job = create()
const none = reason=>({reason,selected:null,finishUs:null})
const goal = (selected,finishUs)=>({reason:'released',selected,finishUs})

// A newly observed change invalidates both prior claims. Even changing
// back to the same driver while the reply is delayed needs a new check.
for (const sequence of [[2],[2,1],[1]]) {
  const d = job(), n = d.prepare('north'), s = d.prepare('south')
  const result = d.depart('north',n,()=>{
    for (const id of sequence) assert.equal(d.assign(id),true)
    return snapshot()
  })
  assert.deepEqual(result,none('reassigned'))
  assert.deepEqual(d.depart('south',s,snapshot()),none('reassigned'))
  const fresh = d.prepare('north')
  assert.equal(fresh.driver,sequence.at(-1))
  assert.deepEqual(d.depart('north',fresh,snapshot()),goal('A',8000000))
}

// A completion inside the other dispatcher's observation window wins.
// Lose the acknowledgement. An old sheet and a new assignment cannot
// recreate a claim. A separate job table would incorrectly release twice.
for (const [first,second] of [['north','south'],['south','north']]) {
  const d = job(), one = d.prepare(first), two = d.prepare(second)
  const result = d.depart(first,one,()=>{
    assert.deepEqual(d.depart(second,two,snapshot()),goal('A',8000000))
    return snapshot()
  })
  assert.deepEqual(result,none('spent'))
  assert.deepEqual(d.depart(second,two,snapshot()),none('spent'))
  assert.equal(d.assign(2),false)
  assert.equal(d.prepare(first,save()),null)
  assert.equal(d.spent(),true)
}

// Initial issuance is single-use, exact-team and register-specific.
{
  const d = job(), other = job(), n = d.prepare('north',save())
  assert.equal(d.prepare('unknown'),null)
  assert.equal(d.prepare('north',save(undefined,9000000)),null)
  assert.equal(d.assign(3),false)
  assert.deepEqual(other.depart('north',n,snapshot()),none('invalid'))
  assert.deepEqual(d.depart('north',structuredClone(n),snapshot()),none('invalid'))
  assert.deepEqual(d.depart('south',n,snapshot()),none('invalid'))
  assert.deepEqual(d.depart('north',n,snapshot()),none('invalid'))
  for (const patch of [{fee:1},{synthetic:1},{deadlineUs:9000000},{witness:{A:true}}]) {
    const attempt = d.prepare('south')
    assert.deepEqual(d.depart('south',attempt,{...snapshot(),...patch}),none('invalid'))
    assert.deepEqual(d.depart('south',attempt,snapshot()),none('invalid'))
  }
  assert.equal(d.spent(),false)
}

// Roll back the clock or replay a prior positive with a fresh timestamp.
// A failed read has still raised the trusted floor on the shared job.
{
  const d = job()
  const send = x=>d.depart('north',d.prepare('north'),x)
  assert.deepEqual(send(snapshot(3900000)),none('unsupported'))
  assert.deepEqual(send(snapshot(3899999)),none('stale'))
  const old = snapshot(3899999)
  old.releaseUs = old.witness.atUs = 3900000
  assert.deepEqual(send(old),none('unsupported'))
  assert.deepEqual(send({...snapshot(),witness:null}),none('unsupported'))
  assert.deepEqual(send(snapshot(4100000)),none('stale'))
  assert.deepEqual(send(snapshot()),goal('A',8000000))
}

// A fresh check loses its race to a newer negative observation.
// A disagreement about the same issue must survive another attempt.
{
  const d = job()
  const late = d.depart('north',d.prepare('north'),()=>{
    assert.deepEqual(d.depart('south',d.prepare('south'),snapshot(3900000)),none('unsupported'))
    return snapshot(3899999)
  })
  assert.deepEqual(late,none('stale'))
  const x = snapshot(4100000)
  x.events.at(-1).throughUs = 7855999
  assert.deepEqual(d.depart('north',d.prepare('north'),x),none('unsupported'))
  // Same issue now claims a longer horizon without a new revision.
  assert.deepEqual(d.depart('south',d.prepare('south'),snapshot()),none('unsupported'))
  const replacement = snapshot()
  replacement.witness.A = 4244000
  replacement.events.push({...replacement.events.at(-1),issuedUs:4244000,receivedUs:4244000})
  assert.deepEqual(d.depart('north',d.prepare('north'),replacement),goal('A',8000000))
}

// A disputed correction must not block an independent B. At this
// deadline the same B message a microsecond later would be insufficient.
{
  const d = job(8864001)
  const first = snapshot(4100000,false,8864001)
  first.events.at(-1).throughUs = 7800000
  assert.deepEqual(d.depart('north',d.prepare('north'),first),none('unsupported'))
  const next = snapshot(4244001,false,8864001)
  next.witness.B = 4244001
  next.events.push(snapshot(4244001,true,8864001).events.at(-1))
  assert.deepEqual(d.depart('south',d.prepare('south'),next),goal('B',8864001))
}

// Check both orders, each at two times. Treat the signed-off paths as
// fixed raw rows. Independent windows use the issuance and delivery times
// directly. Neither dispatcher's receipt history enters this calculation.
const {edges} = require('./check-holdouts').snapshot('freiburg')
const cost = i=>edges[i][8]*3600000/edges[i][5]
const a = cost(432), b = cost(263)+cost(694)
assert.deepEqual([a,b],[3756000,4620000])
function expected(t,alternate,limit) {
  if ((t<3900000 || t>=4100000) && (!alternate || t<4244000) && t+a<=limit)
    return goal('A',t+a)
  if (alternate && t>4244000 && t+b<=Math.min(limit,9000000))
    return goal('B',t+b)
  return null
}
const times = [3412800,3899999,3900000,3999999,4000000,4099999,4100000,4199999,
  4200000,4243999,4244000,4244001,4379999,4380000,4380001,4400000]
let cases = 0, secondWins = 0, bothEligible = 0
for (const t of times) for (const u of times.filter(after=>after>=t))
  for (const alternate of [false,true]) for (const limit of [8000000,8864000,8864001,9000000])
    for (const [first,second] of [['north','south'],['south','north']]) {
      const d = job(limit)
      d.assign(2)
      const one = d.prepare(first), two = d.prepare(second)
      const left = expected(t,alternate,limit), right = expected(u,alternate,limit)
      const x = d.depart(first,one,snapshot(t,alternate,limit))
      const y = d.depart(second,two,snapshot(u,alternate,limit))
      if (left) {
        assert.deepEqual(x,left)
        assert.deepEqual(y,none('spent'))
        if (right) bothEligible++
      } else {
        assert.equal(x.selected,null)
        assert.equal(x.finishUs,null)
        if (right) {
          assert.deepEqual(y,right)
          secondWins++
        } else {
          assert.equal(y.selected,null)
          assert.equal(y.finishUs,null)
        }
      }
      assert.equal(d.spent(),Boolean(left || right))
      cases++
    }
const result = exercise()
assert.deepEqual(result.rows.map(r=>r.reason),
  ['reassigned','unsupported','released','spent','unsupported','deadline','unsupported','released'])
assert.match(report(result),/8,864001 s/)
assert.equal(cases,2176)
console.log({cases,secondWins,bothEligible,lastA:8000000-a,lastB:9000000-b})
