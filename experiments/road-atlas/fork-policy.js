'use strict'
// Synthetic fork only. One final bulletin clears exactly one checkpoint.
// At the fork, a receipt has priority over a timer at the same instant.
const { readFileSync } = require('node:fs')
const { fixedPaths } = require('./fork-window.js')
const schema = 'road-fork-policy/1'
const branches = ['bridge','bypass']

function createForkPolicy() {
  const {paths,bypassCheckpointUs} = fixedPaths()
  const forkUs = paths.bypass.atUs
  return function compare(input) {
    if (!input || input.schema!==schema || input.synthetic!==true || Object.keys(input).length!==4 ||
        !Number.isInteger(input.idleWatts) || input.idleWatts<0 || input.idleWatts>3600 ||
        !Array.isArray(input.histories) || !input.histories.length || input.histories.length>64 ||
        !Array.from(input.histories).every(h=>h && Object.keys(h).length===2 &&
          branches.includes(h.clear) && (h.receivedUs===null || Number.isSafeInteger(h.receivedUs) &&
            h.receivedUs>=paths.roadIssueUs && h.receivedUs<86400e6)))
      throw RangeError('Expected synthetic terminal bulletins')
    const {idleWatts,histories} = input
    const limits = {}
    for (const name of branches) {
      const path = paths[name]
      const checkpointUs = name==='bridge'?path.atUs:bypassCheckpointUs
      const spare = path.atDockMilliWh-4000000
      const waitUs = Math.min(paths.deadlineUs-path.dockUs,
        idleWatts?Math.floor(spare*3600000/idleWatts):Infinity)
      limits[name] = {checkpointUs,lastForkUs:forkUs+waitUs,lastReceiptUs:checkpointUs+waitUs}
    }
    const hindsight = histories.map(({clear,receivedUs})=>{
      const limit = limits[clear]
      const possible = receivedUs!==null && receivedUs<=limit.lastReceiptUs
      const wait = Math.max(0,receivedUs-limit.checkpointUs)
      return {clear,receivedUs,earliestDockUs:possible?paths[clear].dockUs+wait:null}
    })
    const base = {schema,synthetic:true,idleWatts,forkUs,limits,hindsight}
    if (hindsight.some(h=>h.earliestDockUs===null))
      return {...base,result:'infeasible-even-with-foresight',policy:null}

    // On the single no-news history a deterministic choice has just a
    // timeout and a fallback. Every other outcome must be visible by then.
    // Leaving as soon as the bulletin is received can only improve arrival.
    // At the first branch deadline a still-silent run must either take
    // that branch now or already know the other one is its only option.
    const latestUs = Math.min(limits.bridge.lastForkUs,limits.bypass.lastForkUs)
    function attempt(fallback) {
      const other = branches.find(b=>b!==fallback)
      const requiredUs = Math.max(forkUs,...histories.filter(h=>h.clear===other).map(h=>h.receivedUs))
      if (requiredUs>latestUs) return {fallback,requiredUs,latestUs,shortByUs:requiredUs-latestUs}
      const runs = hindsight.map(({clear,receivedUs,earliestDockUs})=>{
        const heard = receivedUs<=requiredUs
        const chosen = heard?clear:fallback
        const departedUs = heard?Math.max(forkUs,receivedUs):requiredUs
        const arrivedUs = limits[chosen].checkpointUs+departedUs-forkUs
        const passedUs = Math.max(arrivedUs,receivedUs)
        const waitUs = passedUs-limits[chosen].checkpointUs
        const dockUs = paths[chosen].dockUs+waitUs
        const remainingMilliWh = paths[chosen].atDockMilliWh-Math.ceil(waitUs*idleWatts/3600000)
        if (chosen!==clear || dockUs>paths.deadlineUs || remainingMilliWh<4000000)
          throw Error('Uncertified synthetic commitment')
        return {observed:heard?clear:null,chosen,departedUs,passedUs,dockUs,remainingMilliWh,
          extraUs:dockUs-earliestDockUs}
      })
      return {fallback,timeoutUs:requiredUs,worstExtraUs:Math.max(...runs.map(r=>r.extraUs)),runs}
    }
    const candidates = branches.map(attempt)
    const policies = candidates.filter(c=>c.runs)
    if (!policies.length) {
      const indices = branches.map(name=>histories.findIndex(h=>h.clear===name && h.receivedUs>latestUs))
      return {...base,result:'indistinguishable',policy:null,
        witness:{asOfUs:latestUs,observed:null,indices},failures:candidates}
    }
    policies.sort((a,b)=>a.worstExtraUs-b.worstExtraUs || a.timeoutUs-b.timeoutUs)
    return {...base,result:'certified',policy:policies[0]}
  }
}

module.exports = { createForkPolicy }
if (require.main===module) {
  const args = process.argv.slice(2)
  if (args.length && (args.length!==1 || args[0]!=='--stdin')) throw RangeError('Expected --stdin')
  const input = args.length?JSON.parse(readFileSync(0,'utf8')):require('./fork-policy.json')
  console.log(JSON.stringify(createForkPolicy()(input),null,2))
}
