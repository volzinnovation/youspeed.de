'use strict'
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const fixture = require('./fork-provider.json')
const review = require('./fork-provider.js').createReview()
const fork = 601766400
const limit = 603420000
const names = ['bridge','bypass']
const basic = review(fixture)
const received = (body,clearance)=>({...fixture,body:{...fixture.body,receivedUs:body},
  clearance:{...fixture.clearance,receivedUs:clearance}})

// Independent event simulation in integer units. Wait for both provider
// packets before entering an approach. Require the road receipt to pass.
function dock(index,entered,receipt,watts) {
  if (receipt===null) return null
  const checkpoint=entered+[31874400,(116+82)*360000/30][index]
  const spent=entered-fork+Math.max(0,receipt-checkpoint)
  const atDock=[876000000,898346400][index]+spent
  const energy=4000000+[0,380][index]-Math.ceil(watts*spent/3600000)
  return atDock<=900000000 && energy>=4000000?{atDock,energy}:null
}
function search(receipts,ready,watts) {
  // At ready or either bulletin try both silent choices. Moving a silent
  // commitment past an instant without any event cannot improve arrival.
  for (const t of [ready,...receipts]) {
    if (t===null || t<ready) continue
    for (const fallback of [0,1]) {
      const works=receipts.every((r,i)=>{
        if (r===null) return false
        const seen=r<=t
        if (!seen && i!==fallback) return false
        const at=seen?Math.max(ready,r):t
        return dock(i,at,r,watts)!==null
      })
      if (works) return true
    }
  }
  return false
}

assert.equal(basic.result,'provider-too-late')
assert.equal(basic.forkUs,fork)
assert.equal(basic.commonLimitUs,limit)
assert.equal(basic.provider.matchesOldBody,true)
assert.equal(basic.policy,null)
assert.deepEqual(basic.roadOnly,{result:'certified',firstDepartureUs:603419700,stale:true})
assert.deepEqual(basic.knownBranch.map(r=>r.dockUs),[877653601,900000001])
const atLimit = review(received(fixture.body.receivedUs,limit))
assert.deepEqual(atLimit.rounded,basic.rounded)
assert.equal(atLimit.policy.timeoutUs,limit)
assert.deepEqual(atLimit.policy.runs.map(r=>[r.heard,r.dockUs]),[[true,877653600],[false,900000000]])
assert.equal(review(received(limit-1000,limit-1000)).rounded.verdict,'guaranteed')
assert.equal(review(received(limit,limit+1000)).rounded.verdict,'impossible')
assert.equal(review(received(600e6,600e6)).rounded.all,250000)
assert.equal(review({...fixture,bridgeUs:limit+1}).result,'provider-too-late')
assert.equal(review({...received(limit,limit),bridgeUs:limit+1}).result,'indistinguishable')

// A single microsecond can instead lose the bridge on energy. Move
// the bridge bulletin to the fork so the road rule alone requires no wait.
const oneTick={...received(fork,fork+1),bridgeUs:fork}
assert.equal(review(oneTick).result,'certified')
assert.equal(review({...received(fork,fork),bridgeUs:fork,idleWatts:1}).result,'certified')
const tight=review({...oneTick,idleWatts:1})
assert.equal(tight.result,'provider-too-late')
assert.equal(tight.commonLimitUs,fork)
assert.deepEqual(tight.knownBranch.map(r=>[r.reason,r.remainingMilliWh]),
  [['below-reserve',3999999],['within-limits',4000379]])

// When one coarse receipt window is entirely early, inspecting
// the other time alone suffices. Swap packet order to check both roles.
for (const k of [0,1]) {
  const x = review(k?received(limit-1000,limit):received(limit,limit-1000)).rounded
  const names = ['body','clearance']
  assert.deepEqual(x.probes[names[k]],{yes:501,no:499,open:0})
  assert.deepEqual(x.probes[names[1-k]],{yes:0,no:0,open:1000})
  assert.equal(x.noCommonRule,499000)
}

// Forward rounding instead of inverting the displayed label. Group the
// million pairs only by the last provider arrival for the road search.
const possible=[]
for (let t=limit-1000;t<=limit+1000;t++)
  if (Math.floor((2*t+1000)/2000)===603420) possible.push(t)
const receipts=[fixture.bridgeUs,fixture.bypassUs]
const permitted = new Map(possible.map(t=>[t,search(receipts,t,0)]))
const counts={unchanged:0,waitRequired:0,noCommonRule:0}
const results={body:new Map(),clearance:new Map(),matched:new Map()}
function add(group,t,verdict) {
  group.set(t,(group.get(t)||0)|(verdict?1:2))
}
for (const body of possible) for (const permission of possible) {
  const ready=Math.max(body,permission)
  const verdict=permitted.get(ready)
  add(results.body,body,verdict)
  add(results.clearance,permission,verdict)
  add(results.matched,ready,verdict)
  if (!verdict) counts.noCommonRule++
  else if (ready<=fixture.bridgeUs) counts.unchanged++
  else counts.waitRequired++
}
assert.deepEqual(counts,{unchanged:40401,waitRequired:210600,noCommonRule:748999})
const probes={}
for (const [key,group] of Object.entries(results)) {
  const values={yes:0,no:0,open:0}
  for (const bit of group.values()) values[['','yes','no','open'][bit]]++
  probes[key]=values
}
assert.deepEqual(probes.body,{yes:0,no:499,open:501})
assert.deepEqual(probes.clearance,probes.body)
assert.deepEqual(probes.matched,{yes:501,no:499,open:0})
assert.deepEqual(basic.rounded,{probes,windows:Array(2).fill({labelUs:limit,firstUs:603419500,lastUs:603420499}),
  all:1000000,...counts,labelsAsExact:true,verdict:'ambiguous'})

// Both transport orders, positive and zero idle draw, individually
// impossible histories, early bulletins, ties and distinct fallback choices.
let comparisons=0, certified=0
for (const watts of [0,1,828,3600])
  for (const b of [600e6,fork,fork+1,limit-1,limit,limit+1,657640800,657640801,null])
    for (const u of [600e6,fork,limit-1,limit,limit+1,605796000,605796001,null])
      for (const t of [600e6,fork,fork+1,limit-1,limit,limit+1,625766400,625766401]) {
        const a=review({...received(600e6,t),idleWatts:watts,bridgeUs:b,bypassUs:u})
        const r=review({...received(t,600e6),idleWatts:watts,bridgeUs:b,bypassUs:u})
        const ready=Math.max(fork,t)
        const ok=search([b,u],ready,watts)
        assert.equal(Boolean(a.policy),ok)
        assert.deepEqual(a.policy,r.policy)
        assert.equal(a.result,r.result)
        assert.equal(a.provider.readyUs,t)
        comparisons+=2
        for (const [i,row] of a.knownBranch.entries())
          assert.equal(row.reason==='within-limits',Boolean(dock(i,ready,[b,u][i],watts)))
        if (!ok) continue
        certified+=2
        for (const [i,row] of a.policy.runs.entries()) {
          const message=[b,u][i]
          assert.ok(row.departedUs>=ready && row.passedUs>=message)
          assert.equal(row.heard,message<=row.departedUs)
          if (!row.heard) assert.equal(a.policy.fallback,names[i])
          assert.deepEqual(dock(i,row.departedUs,message,watts),
            {atDock:row.dockUs,energy:row.remainingMilliWh})
        }
      }

const early=received(fork,fork)
for (const [patch,result] of [
  [received(900000001,limit),'expired-feed'],
  [{body:null},'missing-evidence'],[{clearance:null},'missing-evidence'],
  [{body:{...early.body,issuedUs:546e6}},'previous-issue'],
  [{clearance:{...early.clearance,issuedUs:546e6}},'previous-issue'],
  [{clearance:{...early.clearance,basis:'both'}},'withdrawn-basis'],
  [{clearance:{...early.clearance,energyKWh:30}},'wrong-clearance'],
  [{body:{...early.body,case:'silence'}},'wrong-clearance']
]) {
  const blocked=review({...early,...patch})
  assert.equal(blocked.result,result)
  assert.ok(blocked.roadOnly.stale && !blocked.policy && !blocked.rounded && !blocked.knownBranch)
}
for (const [name,reason] of [['silence','missing-evidence'],['disruption','too-few-free'],['holiday','overlap']]) {
  const blocked=review({...early,body:{...early.body,case:name},clearance:{...early.clearance,case:name}})
  assert.equal(blocked.result,'upstream-'+reason)
  assert.equal(blocked.policy,null)
}
for (const change of [{extra:null},{synthetic:false},{bridgeUs:599999999},{idleWatts:3601},
  {body:{...early.body,receivedUs:599999999}},{clearance:{...early.clearance,issuedUs:599e6}},
  {body:{...early.body,case:'real'}},{clearance:{...early.clearance,receivedUs:fork+0.5}}])
  assert.throws(()=>review({...early,...change}),RangeError)

const run=(...args)=>spawnSync(process.execPath,[require.resolve('./fork-provider.js'),...args],
  {input:JSON.stringify(early),encoding:'utf8',timeout:15000})
assert.deepEqual(JSON.parse(run().stdout),basic)
assert.deepEqual(JSON.parse(run('--stdin').stdout),review(early))
assert.match(run('--bericht').stdout,/Keine Fahranweisung[\s\S]*748999/)
assert.equal(run('--unknown').status,2)
console.log({comparisons,certified,roundedPairs:possible.length**2,...counts,probes})
