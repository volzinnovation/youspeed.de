'use strict'
// Two mutually exclusive histories for a fixed synthetic approach to Ost.
const { readFileSync } = require('node:fs')
const { isDeepStrictEqual } = require('node:util')
const { loadStudy } = require('./incident.js')
const { createReview } = require('./route-review.js')
const { createEnrouteReview } = require('./enroute-review.js')
const { timedNetwork } = require('./journey.js')
const graph = require('./graph.js')
const schema = 'road-fork-window/1'
const roadIssueUs = 600e6

function fixedPaths() {
  // Move departure and the outage issue 24 s earlier.
  // Both approaches are available for inspection before the road update.
  const trip = structuredClone(require('./enroute-review.json'))
  const {departure,pauseUs} = trip
  const {timing,clearances} = departure.source
  timing.queries[0]-=24
  timing.schedule[1]-=24
  for (const item of [...timing.messages,...clearances]) {
    if (item.issued===570) { item.issued-=24; item.received-=24 }
  }
  const start = timing.queries[0]
  const update = createEnrouteReview()(trip)
  if (update.selected!=='Ost') throw RangeError('Unexpected comparison')
  const {roads,way} = loadStudy()
  const network = timedNetwork(roads,graph)
  const {prepare} = createReview()
  function fixed(closed) {
    const request = structuredClone(departure)
    if (closed) request.source.timing.messages.find(m=>m.source==='road').value='closed'
    const stop = prepare(request).alternatives.find(a=>a.stop==='Ost')
    const leg = network.leg(request.from,stop.connector.node,
      {day:6,start,wet:false,flip:null,closedWays:new Set(closed?[way]:[])})
    if (!leg || !isDeepStrictEqual(leg.steps.map(s=>s.arc.edge),stop.inbound))
      throw RangeError('Unexpected fixed approach')
    return {steps:leg.steps,dockUs:Math.round(stop.ageAtDock*1e6)+pauseUs,
      atDockMilliWh:Math.round(stop.atDockKWh*1e6)}
  }
  const direct = fixed(false), bypass = fixed(true)
  const index = direct.steps.findIndex((s,i)=>s.arc.edge!==bypass.steps[i]?.arc.edge)
  const onBridge = s=>roads.edges[s.arc.edge][2]===way
  if (index<=update.checkpoint.sections || direct.steps.findIndex(onBridge)<=index ||
      direct.steps.filter(onBridge).length!==1 ||
      bypass.steps.some(onBridge) || direct.dockUs!==update.alternatives.find(a=>a.stop==='Ost').dockUs)
    throw RangeError('No verified fork before the bridge')
  const at = step=>start*1e6+Math.round(step.enter*1e6)+pauseUs
  const forkUs = at(direct.steps[index]), bridgeUs = at(direct.steps.find(onBridge))
  const deadlineUs = departure.feedThroughUs
  const window = (path,atUs)=>({atUs,dockUs:path.dockUs,atDockMilliWh:path.atDockMilliWh,
    lastByTimeUs:atUs+deadlineUs-path.dockUs})
  const paths = {sharedSections:index,deadlineUs,roadIssueUs,bypass:window(bypass,forkUs),
    bridge:window(direct,bridgeUs)}
  return {paths,bypassCheckpointUs:at(bypass.steps[index+2])}
}

function createForkWindow() {
  const {paths} = fixedPaths()
  return function review(input) {
    const time = t=>Number.isSafeInteger(t) && t>=roadIssueUs && t<86400e6
    if (!input || input.schema!==schema || input.synthetic!==true || Object.keys(input).length!==7 ||
        !(input.closedReceivedUs===null || time(input.closedReceivedUs)) ||
        !(input.reopenedUs===null || time(input.reopenedUs) && input.reopenedUs>roadIssueUs) ||
        !(input.openReceivedUs===null || time(input.openReceivedUs) && input.reopenedUs!==null &&
          input.openReceivedUs>=input.reopenedUs) ||
        !Number.isSafeInteger(input.idleWatts) || input.idleWatts<0 || input.idleWatts>3600 ||
        !Array.isArray(input.queriesUs) || !input.queriesUs.length || input.queriesUs.length>64 ||
        !Array.from(input.queriesUs).every((t,i)=>time(t) && (!i || t>input.queriesUs[i-1])))
      throw RangeError('Expected ordered synthetic checks and valid receipt times')
    const {closedReceivedUs,reopenedUs,openReceivedUs,idleWatts} = input
    const history = input.queriesUs.map(asOfUs=>{
      if (asOfUs>paths.deadlineUs) return {asOfUs,reason:'expired'}
      // The scheduled issue suspends the old clearance. Only a received
      // terminal opening confirms availability through the deadline.
      const road = openReceivedUs!==null && openReceivedUs<=asOfUs?
        {state:'open',issuedUs:reopenedUs,receivedUs:openReceivedUs}:
        closedReceivedUs!==null && closedReceivedUs<=asOfUs?
          {state:'closed',issuedUs:roadIssueUs,receivedUs:closedReceivedUs}:{state:'unknown'}
      function held(path,needsOpening) {
        const waitUs = asOfUs-path.atUs
        if (waitUs<0) return {reason:'before-checkpoint'}
        const dockUs = path.dockUs+waitUs
        const slackUs = paths.deadlineUs-dockUs
        const atDockMilliWh = path.atDockMilliWh-Math.ceil(waitUs*idleWatts/3600000)
        const reason = slackUs<0?'late':atDockMilliWh<4000000?'below-reserve':
          needsOpening && road.state!=='open'?'opening-unconfirmed':'within-limits'
        return {waitUs,dockUs,slackUs,atDockMilliWh,reason}
      }
      return {asOfUs,road,heldAtFork:held(paths.bypass,false),
        leftForkImmediately:{forkPassed:asOfUs>paths.bypass.atUs,heldAtBridge:held(paths.bridge,true)}}
    })
    const limits = structuredClone(paths)
    for (const path of [limits.bypass,limits.bridge]) {
      const energyUs = idleWatts?Math.floor((path.atDockMilliWh-4000000)*3600000/idleWatts):Infinity
      path.lastWithinLimitsUs = Math.min(path.lastByTimeUs,path.atUs+energyUs)
    }
    return {schema,synthetic:true,idleWatts,paths:limits,history}
  }
}

module.exports = { createForkWindow, fixedPaths }
if (require.main===module) {
  const args = process.argv.slice(2)
  if (args.length && (args.length!==1 || args[0]!=='--stdin')) throw RangeError('Expected --stdin')
  const input = args.length?JSON.parse(readFileSync(0,'utf8')):require('./fork-window.json')
  console.log(JSON.stringify(createForkWindow()(input),null,2))
}
