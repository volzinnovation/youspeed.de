'use strict'
// Synthetic two-branch exercise. Rounded receipt labels are evidence
// about possible deliveries. The decision timer retains microseconds.
const { readFileSync } = require('node:fs')
const { createForkPolicy } = require('./fork-policy.js')
const schema = 'road-fork-precision/1'
const branches = ['bridge','bypass']

function createPrecisionReview() {
  const solve = createForkPolicy()
  return function review(input) {
    if (!input || input.schema!==schema || input.synthetic!==true || Object.keys(input).length!==6 ||
        ![1,10,100,1000,10000,100000,1000000].includes(input.quantumUs) ||
        !Number.isInteger(input.idleWatts) || input.idleWatts<0 || input.idleWatts>3600 ||
        ![input.bridgeUs,input.bypassUs].every(t=>Number.isSafeInteger(t) &&
          t>=600e6 && t<=900e6 && t%input.quantumUs===0))
      throw RangeError('Expected two synthetic, aligned receipt labels')
    const {quantumUs,idleWatts} = input
    // Nearest quantum with half ties rounded toward the later label.
    const windows = branches.map(clear=>{
      const labelUs = input[clear+'Us']
      const start = labelUs-Math.floor(quantumUs/2)
      return {clear,labelUs,firstUs:Math.max(600e6,start),lastUs:start+quantumUs-1}
    })
    const check = (field,delay=0)=>solve({schema:'road-fork-policy/1',synthetic:true,idleWatts,
      histories:windows.map(w=>({clear:w.clear,receivedUs:w[field]+delay}))})
    const nominal = check('labelUs')
    const {limits,forkUs} = nominal
    const forkLimitUs = Math.min(...branches.map(b=>limits[b].lastForkUs))
    if (branches.some(b=>limits[b].checkpointUs<=forkLimitUs))
      throw RangeError('Expected checkpoints strictly after the common decision window')

    // A policy for the two latest receipts works for every earlier
    // receipt. If those endpoints fail, they witness a possible failure.
    function at(delay) {
      const {result,policy,hindsight} = check('lastUs',delay)
      return {delayUs:delay,result,
        latestUs:hindsight.map(h=>h.receivedUs),
        rule:policy && {timeoutUs:policy.timeoutUs,fallback:policy.fallback,
          worstExtraUs:policy.worstExtraUs}}
    }
    const recognition = forkLimitUs-Math.min(...windows.map(w=>w.lastUs))
    const delivery = Math.min(...windows.map(w=>limits[w.clear].lastReceiptUs-w.lastUs))
    const budget = Math.min(recognition,delivery)
    const guaranteed = at(0)
    const last = budget<0?null:at(budget)
    const failure = at(Math.max(0,budget+1))
    if ((last && !last.rule) || failure.rule) throw Error('Delay bounds disagree with replay')

    // A timer optimized for no extra delay need not survive even when a
    // later timer still works. Never infer permission to pass from silence.
    let fixedRuleFailure=null
    if (guaranteed.rule) {
      const {timeoutUs,fallback}=guaranteed.rule
      const other=windows.find(w=>w.clear!==fallback)
      const margin=timeoutUs-other.lastUs
      fixedRuleFailure={delayUs:Math.min(margin,delivery)+1,
        reason:margin<delivery?'wrong-branch':'late-checkpoint'}
    }

    // Count exact two-history problems, not probabilities. Only the two
    // individually feasible tails can fail solely for lack of information.
    let all=1, feasible=1, indistinguishable=1
    for (const {clear,firstUs,lastUs} of windows) {
      const end = Math.min(lastUs,limits[clear].lastReceiptUs)
      all*=lastUs-firstUs+1
      feasible*=Math.max(0,end-firstUs+1)
      indistinguishable*=Math.max(0,end-Math.max(firstUs,forkLimitUs+1)+1)
    }
    return {schema,synthetic:true,quantumUs,idleWatts,forkUs,forkLimitUs,windows,
      pointResult:nominal.result,
      exactPairs:{all,certified:feasible-indistinguishable,indistinguishable,
        infeasible:all-feasible},
      guaranteed,fixedRuleFailure,lastCertified:last,firstFailure:failure}
  }
}

module.exports = { createPrecisionReview }
if (require.main===module) {
  const args = process.argv.slice(2)
  if (args.length && (args.length!==1 || args[0]!=='--stdin')) throw RangeError('Expected --stdin')
  const sample = require('./fork-precision.json')
  const review = createPrecisionReview()
  const result = args.length?review(JSON.parse(readFileSync(0,'utf8'))):
    [review(sample),review({...sample,bridgeUs:sample.bridgeUs-sample.quantumUs})]
  console.log(JSON.stringify(result,null,2))
}
