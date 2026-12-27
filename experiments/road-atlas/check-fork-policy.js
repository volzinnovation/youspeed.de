'use strict'
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const { join } = require('node:path')
const fixture = require('./fork-policy.json')
const compare = require('./fork-policy.js').createForkPolicy()
const fork = 601766400, last = 603420000
const bridge = receivedUs=>({clear:'bridge',receivedUs})
const bypass = receivedUs=>({clear:'bypass',receivedUs})
const review = (histories,idleWatts=0)=>compare({...fixture,histories,idleWatts})
const impossible = compare(fixture)
assert.equal(impossible.result,'indistinguishable')
assert.deepEqual(impossible.witness,{asOfUs:last,observed:null,indices:[0,1]})
assert.deepEqual(impossible.failures.map(f=>f.shortByUs),[1,1])
assert.deepEqual(impossible.hindsight.map(h=>h.earliestDockUs),[876000000,898346400])
assert.deepEqual(impossible.limits.bypass,
  {checkpointUs:604142400,lastForkUs:603420000,lastReceiptUs:605796000})

// The fallback must be the one that might still receive its bulletin.
// Reversing the hidden histories must preserve the observable choice.
for (const pair of [[bypass(last),bridge(last+1)],[bridge(last),bypass(last+1)]]) {
  const {policy}=review(pair)
  assert.equal(policy.timeoutUs,last)
  assert.equal(policy.worstExtraUs,1653600)
  assert.equal(policy.fallback,pair[1].clear)
  assert.deepEqual(policy.runs.map(r=>r.observed),[pair[0].clear,null])
  assert.deepEqual(review([...pair].reverse()).policy,{...policy,runs:[...policy.runs].reverse()})
}
const later = review([bridge(650e6),bypass(602e6)]).policy
assert.equal(later.timeoutUs,602e6)
assert.equal(later.worstExtraUs,233600)
assert.equal(later.runs[0].passedUs,650e6)
assert.equal(later.runs[0].extraUs,0)
assert.equal(review([bridge(650e6),bypass(602e6)],1).result,'infeasible-even-with-foresight')
assert.equal(review([bridge(fork+1),bypass(fork+1)],1).result,'indistinguishable')
assert.equal(review([bridge(fork+1),bypass(fork)],1).result,'certified')

// Independent finite decision tree. At each candidate instant either commit
// all still-silent histories to the same branch, or keep waiting. A time
// between receipts cannot improve on committing at the previous receipt.
const paths = {
  bridge:{drive:31874400,dock:876000000,spare:0},
  bypass:{drive:(116+82)*360000/30,dock:898346400,spare:380}
}
function outcome(h,name,at,watts) {
  if (name!==h.clear || h.receivedUs===null) return null
  const path = paths[name]
  const wait = at-fork+Math.max(0,h.receivedUs-at-path.drive)
  if (BigInt(wait)*BigInt(watts)>BigInt(path.spare)*3600000n || path.dock+wait>900e6) return null
  return path.dock+wait
}
function search(histories,watts) {
  const earliest = histories.map(h=>outcome(h,h.clear,fork,watts))
  if (earliest.includes(null)) return {result:'infeasible-even-with-foresight'}
  let best=Infinity
  const times = new Set([fork,...histories.map(h=>Math.max(fork,h.receivedUs))])
  for (const t of times) for (const fallback of Object.keys(paths)) {
    const dock = histories.map(h=>h.receivedUs<=t?
      outcome(h,h.clear,Math.max(fork,h.receivedUs),watts):outcome(h,fallback,t,watts))
    if (dock.includes(null)) continue
    best=Math.min(best,Math.max(...dock.map((value,i)=>value-earliest[i])))
  }
  return best===Infinity?{result:'indistinguishable'}:{result:'certified',worstExtraUs:best}
}
const events = [bridge(600e6),bridge(fork+1),bridge(last),bridge(657640800),bridge(null),
  bypass(fork),bypass(603418573),bypass(last+1),bypass(605796000),bypass(605796001)]
const counts = {}
for (const watts of [0,1,828]) for (let mask=1;mask<2**events.length;mask++) {
  const histories=events.filter((_,i)=>mask & (1<<i))
  const expected=search(histories,watts)
  const {result,policy,witness}=review(histories,watts)
  assert.equal(result,expected.result)
  counts[result]=(counts[result]||0)+1
  if (policy) {
    assert.equal(policy.worstExtraUs,expected.worstExtraUs)
    for (const [i,row] of policy.runs.entries()) {
      const h=histories[i]
      assert.equal(outcome(h,row.chosen,row.departedUs,watts),row.dockUs)
      assert.ok(row.passedUs>=h.receivedUs)
      const path=paths[row.chosen]
      const energy=BigInt(row.dockUs-path.dock)*BigInt(watts)
      assert.equal(row.remainingMilliWh,4000000+path.spare-Number((energy+3599999n)/3600000n))
      if (row.observed===null) {
        assert.ok(row.departedUs<h.receivedUs)
        assert.equal(row.chosen,policy.fallback)
      } else assert.equal(row.departedUs,Math.max(fork,h.receivedUs))
    }
  } else if (witness) {
    const pair=witness.indices.map(i=>histories[i])
    assert.deepEqual(pair.map(h=>h.clear),['bridge','bypass'])
    assert.ok(pair.every(h=>h.receivedUs>witness.asOfUs))
  }
}
assert.deepEqual(counts,{certified:229,indistinguishable:216,'infeasible-even-with-foresight':2624})

for (const patch of [{extra:null},{synthetic:false},{histories:[]},{idleWatts:0.1},{idleWatts:3601},
  {histories:[bridge(599999999)]},{histories:[bypass(603420000.1)]},{histories:[{...bridge(fork),id:1}]},
  {histories:[{clear:'either',receivedUs:fork}]},{histories:Array(65).fill(bridge(fork))}])
  assert.throws(()=>compare({...fixture,...patch}),RangeError)
for (const args of [[],['--stdin']])
  assert.deepEqual(JSON.parse(execFileSync(process.execPath,[join(__dirname,'fork-policy.js'),...args],
    {input:JSON.stringify(fixture),encoding:'utf8',timeout:15000})),impossible)
console.log(counts)
