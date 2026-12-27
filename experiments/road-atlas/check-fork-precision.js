'use strict'
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const { join } = require('node:path')
const sample = require('./fork-precision.json')
const review = require('./fork-precision.js').createPrecisionReview()
const early = {...sample,bridgeUs:603419000}
const fork=601766400
const paths=[
  {name:'bridge',drive:31874400,dock:876000000,spare:0},
  {name:'bypass',drive:2376000,dock:898346400,spare:380}
]

// Recover the raw labels by forward rounding. No inverse endpoints or
// timeout formula from the precision review enter this independent search.
function matching(label,q) {
  const values=[]
  for (let t=label-q;t<=label+q;t++) {
    if (t>=600e6 && Math.floor((2*t+q)/(2*q))*q===label) values.push(t)
  }
  return values
}

function dock(path,receipt,departure,watts) {
  const arrival=departure+path.drive
  const spent=departure-fork+Math.max(0,receipt-arrival)
  if (spent*watts>path.spare*3600000 || spent+path.dock>900e6) return Infinity
  return spent+path.dock
}

// At a receipt or at the fork, compare each possible silent commitment.
// With no new observation, moving a commitment earlier never increases cost.
function decide(a,b,watts) {
  if (!Number.isFinite(dock(paths[0],a,fork,watts)+dock(paths[1],b,fork,watts))) return 'infeasible'
  for (const t of [fork,Math.max(fork,a),Math.max(fork,b)]) for (const fallback of [0,1]) {
    if (a>t && fallback!==0 || b>t && fallback!==1) continue
    const one=dock(paths[0],a,Math.max(fork,Math.min(t,a)),watts)
    const two=dock(paths[1],b,Math.max(fork,Math.min(t,b)),watts)
    if (Number.isFinite(one+two)) return 'certified'
  }
  return 'indistinguishable'
}

function verify(input) {
  const result=review(input)
  const {quantumUs:q,idleWatts:watts}=input
  const ranges=[matching(input.bridgeUs,q),matching(input.bypassUs,q)]
  for (const [i,row] of ranges.entries()) {
    assert.equal(result.windows[i].firstUs,row[0])
    assert.equal(result.windows[i].lastUs,row.at(-1))
  }
  const counts={all:0,certified:0,infeasible:0,indistinguishable:0}
  for (const a of ranges[0]) for (const b of ranges[1]) {
    counts.all++
    counts[decide(a,b,watts)]++
  }
  assert.deepEqual(result.exactPairs,counts)
  if (result.fixedRuleFailure) {
    const {timeoutUs,fallback}=result.guaranteed.rule
    const survives=delay=>ranges.every((range,i)=>{
      const receipt=range.at(-1)+delay
      if (receipt>timeoutUs && fallback!==paths[i].name) return false
      return Number.isFinite(dock(paths[i],receipt,Math.max(fork,Math.min(receipt,timeoutUs)),watts))
    })
    assert.ok(survives(result.fixedRuleFailure.delayUs-1))
    assert.ok(!survives(result.fixedRuleFailure.delayUs))
  }
  for (const attempt of [result.guaranteed,result.lastCertified]) {
    if (!attempt?.rule) continue
    const {timeoutUs,fallback,worstExtraUs}=attempt.rule
    let worst=0
    for (const [i,range] of ranges.entries()) {
      const path=paths[i]
      for (let receipt=range[0];receipt<=range.at(-1)+attempt.delayUs;receipt++) {
        const heard=receipt<=timeoutUs
        if (!heard) assert.equal(fallback,path.name)
        const arrival=dock(path,receipt,heard?Math.max(fork,receipt):timeoutUs,watts)
        assert.ok(Number.isFinite(arrival))
        worst=Math.max(worst,arrival-dock(path,receipt,fork,watts))
      }
    }
    assert.equal(worst,worstExtraUs)
  }
  const {firstFailure,lastCertified}=result
  assert.equal(firstFailure.delayUs,lastCertified?lastCertified.delayUs+1:0)
  const [a,b]=ranges.map(t=>t.at(-1)+firstFailure.delayUs)
  assert.deepEqual(firstFailure.latestUs,[a,b])
  assert.equal(decide(a,b,watts),firstFailure.result==='indistinguishable'?'indistinguishable':'infeasible')
  assert.equal(firstFailure.rule,null)
  return result
}

const rounded=verify(sample)
assert.equal(rounded.pointResult,'certified')
assert.equal(rounded.guaranteed.result,'indistinguishable')
assert.equal(rounded.exactPairs.indistinguishable,249001)
const robust=verify(early)
assert.equal(robust.guaranteed.rule.worstExtraUs,1653099)
assert.deepEqual(robust.fixedRuleFailure,{delayUs:1,reason:'wrong-branch'})
assert.equal(robust.lastCertified.delayUs,501)
assert.equal(robust.firstFailure.delayUs,502)
assert.equal(robust.firstFailure.result,'indistinguishable')
const late=verify({...sample,bridgeUs:657640000,bypassUs:600000000})
assert.equal(late.firstFailure.delayUs,302)
assert.equal(late.firstFailure.result,'infeasible-even-with-foresight')
assert.equal(verify({...early,quantumUs:1}).firstFailure.delayUs,1001)
assert.equal(verify({...sample,quantumUs:10,idleWatts:1,bridgeUs:601766400}).firstFailure.delayUs,0)
for (const patch of [{extra:null},{synthetic:false},{quantumUs:3},{quantumUs:0},{idleWatts:-1},
    {bridgeUs:603420001},{bypassUs:599999000},{bridgeUs:null},{bypassUs:900001000}])
  assert.throws(()=>review({...sample,...patch}),RangeError)
for (const args of [[],['--stdin']])
  assert.deepEqual(JSON.parse(execFileSync(process.execPath,[join(__dirname,'fork-precision.js'),...args],
    {input:JSON.stringify(sample),encoding:'utf8',timeout:15000})),args.length?rounded:[rounded,robust])
console.log({same:rounded.exactPairs,earlier:robust.exactPairs,checkpoint:late.exactPairs,
  firstLostUs:robust.firstFailure.delayUs})
