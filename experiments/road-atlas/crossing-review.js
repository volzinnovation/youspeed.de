'use strict'
// Retrospective only. No new route or instruction to continue.
const { readFileSync } = require('node:fs')
const { isDeepStrictEqual } = require('node:util')
const { loadStudy } = require('./incident.js')
const { createReview } = require('./route-review.js')
const { createEnrouteReview } = require('./enroute-review.js')
const { timedNetwork } = require('./journey.js')
const graph = require('./graph.js')
const trip = require('./enroute-review.json')
const schema = 'road-crossing-review/1'

function passage() {
  const {roads,way} = loadStudy()
  const original = createReview().prepare(trip.departure)
  const result = createEnrouteReview()(trip)
  if (result.selected!=='Ost' || result.update.case!=='outage' || original.context.closed)
    throw RangeError('Expected the fixed Ost comparison with an open bridge')
  const stop = original.alternatives.find(a=>a.stop===result.selected)
  const dock = result.alternatives.find(a=>a.stop===stop.stop)
  const {age,from} = original.context
  const leg = timedNetwork(roads,graph).leg(from,stop.connector.node,
    {day:6,start:age,wet:false,flip:null,closedWays:new Set()})
  const {sections,resumeUs} = result.checkpoint
  const onWay = s=>roads.edges[s.arc.edge][2]===way
  const time = seconds=>age*1e6+Math.round(seconds*1e6)+trip.pauseUs
  if (!leg || !isDeepStrictEqual(leg.steps.map(s=>s.arc.edge),stop.inbound) ||
      leg.steps.filter(onWay).length!==1 || leg.steps.findIndex(onWay)<sections ||
      time(leg.steps[sections-1].exit)!==resumeUs ||
      time(leg.seconds+stop.connector.eachWaySeconds)!==dock.dockUs)
    throw RangeError('The reviewed road path or pause changed')
  const step = leg.steps.find(onWay)
  return {way,section:step.arc.edge,resumeUs,enterUs:time(step.enter),exitUs:time(step.exit),
    originalIssueUs:result.update.issue*1e6,originalReceiptUs:result.update.roadReceived*1e6}
}

function validate(input,resumeUs) {
  const shape = (obj,keys)=>obj && typeof obj==='object' && !Array.isArray(obj) &&
    Object.keys(obj).length===keys.length && keys.every(k=>Object.hasOwn(obj,k))
  const time = n=>Number.isSafeInteger(n) && n>resumeUs && n<86400e6
  const ordered = xs=>Array.isArray(xs) && xs.length<=64 &&
    Array.from(xs).every((n,i)=>time(n) && (!i || xs[i-1]<n))
  if (!shape(input,['schema','synthetic','scheduleUs','messages','queriesUs']) ||
      input.schema!==schema || input.synthetic!==true || !ordered(input.scheduleUs) ||
      !ordered(input.queriesUs) || !input.queriesUs.length ||
      !Array.isArray(input.messages) || input.messages.length>256)
    throw RangeError('Expected scheduled synthetic road observations after the pause')
  for (const row of input.messages) {
    if (!shape(row,['issuedUs','receivedUs','value']) || !input.scheduleUs.includes(row.issuedUs) ||
        !time(row.receivedUs) || row.receivedUs<row.issuedUs || !['open','closed'].includes(row.value))
      throw RangeError('Invalid road observation')
  }
}

function createCrossingReview() {
  const crossing = passage()
  const {resumeUs,enterUs,exitUs,originalIssueUs,originalReceiptUs} = crossing
  return function review(input) {
    validate(input,resumeUs)
    // Each scheduled report replaces the preceding state from its effective
    // instant. A late older report can fill a hole even after a reopening.
    const issues = [originalIssueUs,...input.scheduleUs]
    const history = input.queriesUs.map(asOfUs=>{
      if (asOfUs<exitUs) return {asOfUs,reason:'before-exit'}
      if (asOfUs>trip.departure.roadThroughS*1e6) return {asOfUs,reason:'expired-road'}
      const spans = []
      for (const [i,issuedUs] of issues.entries()) {
        const fromUs = Math.max(issuedUs,enterUs)
        const untilUs = Math.min(issues[i+1]??exitUs,exitUs)
        if (fromUs>=untilUs) continue
        const firstReceiptUs = {open:issuedUs===originalIssueUs?originalReceiptUs:null,closed:null}
        for (const m of input.messages) {
          if (m.issuedUs!==issuedUs || m.receivedUs>asOfUs) continue
          firstReceiptUs[m.value] = Math.min(firstReceiptUs[m.value]??Infinity,m.receivedUs)
        }
        const values = Object.keys(firstReceiptUs).filter(k=>firstReceiptUs[k]!==null)
        const state = !values.length?'missing':values.length>1?'conflict':values[0]
        spans.push({issuedUs,fromUs,untilUs,state,firstReceiptUs})
      }
      const reason = spans.some(s=>s.state==='conflict')?'conflicting-road':
        spans.some(s=>s.state==='missing')?'awaiting-road':null
      if (reason) return {asOfUs,reason,spans}
      const closedUs = spans.reduce((n,s)=>n+(s.state==='closed'?s.untilUs-s.fromUs:0),0)
      return {asOfUs,reason:closedUs?'recorded-closure':'no-recorded-closure',closedUs,spans}
    })
    return {schema,synthetic:true,crossing:{...crossing},history}
  }
}

module.exports = { createCrossingReview }
if (require.main===module) {
  const args = process.argv.slice(2)
  if (args.length && (args.length!==1 || args[0]!=='--stdin')) throw RangeError('Expected --stdin')
  const input = args.length?JSON.parse(readFileSync(0,'utf8')):require('./crossing-review.json')
  console.log(JSON.stringify(createCrossingReview()(input),null,2))
}
