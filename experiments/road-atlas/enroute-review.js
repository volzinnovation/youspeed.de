'use strict'
// Hypothetical progress along a previously compared path. No new routes.
const { readFileSync } = require('node:fs')
const { isDeepStrictEqual } = require('node:util')
const { loadStudy } = require('./incident.js')
const { evidenceAt } = require('./incident-timing.js')
const { createReplay, projection } = require('./source-clearance.js')
const { createReview } = require('./route-review.js')
const { timedNetwork } = require('./journey.js')
const graph = require('./graph.js')

const schema = 'road-enroute-review/1'
const hold = reason => ({schema,synthetic:true,selected:null,reason})
function scaled(value,scale) {
  const n = Math.round(value*scale)
  if (!Number.isSafeInteger(n) || Math.abs(value*scale-n)>1e-5)
    throw RangeError('Outside the integer fixture grid')
  return n
}

function createEnrouteReview() {
  const {prepare} = createReview()
  const replay = createReplay()
  const network = timedNetwork(loadStudy().roads,graph)

  return function review(input) {
    const whole = (n,max) => Number.isSafeInteger(n) && n>=0 && n<=max
    if (!input || input.schema!==schema || input.synthetic!==true ||
        Object.keys(input).length!==5 || !input.departure || !whole(input.pauseUs,60000000) ||
        !(input.pauseMilliWh===null || whole(input.pauseMilliWh,30000000)) ||
        (input.pauseUs===0 && input.pauseMilliWh>0))
      throw RangeError('Expected one synthetic update and a pause of at most 60 seconds')
    const {departure,pauseUs,pauseMilliWh} = input
    const {from,to,source,roadWithdrawnAtS,roadThroughS,feedThroughUs,initialMilliWh} = departure
    const original = prepare(departure)
    if (!original.selected) return hold(original.reason)
    const {age,closed} = original.context
    const {timing,energyKWh} = source
    if (from!==2644 || to!==6256 || closed || original.context.case!=='holiday' ||
        original.selected!=='Mitte' || timing.schedule.length!==2 || timing.schedule[1]<=age)
      throw RangeError('Expected the open Sunday Mitte approach and one later issue')
    const chosen = original.alternatives.find(a=>a.stop===original.selected)
    const clock = {day:6,start:age,wet:false,flip:null,closedWays:new Set()}
    const leg = network.leg(from,chosen.connector.node,clock)
    if (!leg || !isDeepStrictEqual(leg.steps.map(s=>s.arc.edge),chosen.inbound))
      return hold('unsupported-approach')

    // Messages are timestamped in whole seconds. A report at 581 is
    // invisible at 580.3512. Expiry is an inclusive instant, not a bucket.
    function current(timeUs) {
      if (roadWithdrawnAtS!==null && timeUs>=roadWithdrawnAtS*1e6) return hold('withdrawn-road')
      if (timeUs>roadThroughS*1e6) return hold('expired-road')
      if (timeUs>feedThroughUs) return hold('expired-feed')
      const now = Math.floor(timeUs/1e6)
      const [frame] = replay({...source,timing:{...timing,queries:[now]}}).history
      // Only use the evidence checks. Starting again at the original
      // depot here would count the already traveled road a second time.
      if (!frame.alternatives) return hold(frame.reason)
      if (frame.closed!==closed) return hold('road-changed')
      if (frame.grant!==original.context.grant) return hold('source-basis-changed')
      const {feed,road} = evidenceAt(timing,now)
      const body = projection(feed.value,energyKWh,frame.grant)
      if (!body.ranking.length) return hold('upstream-'+body.reason.replaceAll('_','-'))
      const clearedAt = Math.min(...source.clearances.filter(c=>c.issued===frame.issue && c.received<=now)
        .map(c=>c.received))
      return {body,update:{issue:frame.issue,case:feed.value,roadReceived:road.firstReceived,
        feedReceived:feed.firstReceived,clearedAt}}
    }

    let traveledDm=0
    for (const [i,step] of leg.steps.entries()) {
      traveledDm+=scaled(step.arc.meters,10)
      const atUs = age*1e6+scaled(step.exit,1e6)
      const visible = current(atUs)
      if (['awaiting-evidence','awaiting-clearance'].includes(visible.reason)) continue
      if (visible.reason) return visible
      if (visible.update.issue!==timing.schedule[1]) continue
      // This is the first fully observed checkpoint. Later evidence
      // cannot retroactively move the comparison to an earlier junction.
      const resumeUs = atUs+pauseUs
      const ready = current(resumeUs)
      if (ready.reason) return ready
      if (pauseMilliWh===null) return hold('unknown-pause-energy')
      const remainingMilliWh = initialMilliWh-20*traveledDm
      const resumeMilliWh = remainingMilliWh-pauseMilliWh
      if (resumeMilliWh<4000000) return hold('reserve-during-pause')
      const prefix = chosen.inbound.slice(0,i+1)
      const checkpoint = {atUs,resumeUs,sections:prefix.length,traveledDm,remainingMilliWh,resumeMilliWh}
      const alternatives = original.alternatives.map(prior=>{
        const {stop} = prior
        const status = ready.body.alternatives.find(row=>row.stop===stop)
        if (status.eligibility!=='free') return {stop,reason:status.eligibility}
        if (!prior.inbound) return {stop,reason:prior.reason}
        if (!isDeepStrictEqual(prior.inbound.slice(0,prefix.length),prefix))
          return {stop,reason:'missed-branch'}
        const dockUs = scaled(prior.ageAtDock,1e6)+pauseUs
        const slackUs = feedThroughUs-dockUs
        if (slackUs<0) return {stop,reason:'stale-at-dock',slackUs}
        const atDockMilliWh = scaled(prior.atDockKWh,1e6)-pauseMilliWh
        if (atDockMilliWh<4000000) return {stop,reason:'reserve-before-charge',atDockMilliWh}
        // All retained free rows keep the same power and nominal wait.
        // The entire fixed route finishes before Sunday's 06:00 change.
        const earliest = scaled(prior.arrivalS[0],1e6)+pauseUs
        const latest = earliest+status.uncertainty_s*1e6
        if (latest>=21600e6) throw RangeError('Outside the dry overnight interval')
        return {stop,reason:'unranked',dockUs,slackUs,atDockMilliWh,arrivalUs:[earliest,latest]}
      })
      const eligible = alternatives.filter(a=>a.arrivalUs)
      const first = eligible.find(a=>eligible.every(b=>a===b || a.arrivalUs[1]<b.arrivalUs[0]))
      const reason = eligible.length<2?'too-few-continuations':first?'separated':'route-overlap'
      const selected = reason==='separated'?first.stop:null
      if (selected) for (const row of eligible) row.reason=row===first?'selected':'later'
      return {schema,synthetic:true,selected,reason,update:ready.update,checkpoint,alternatives}
    }
    return hold('no-update-before-connector')
  }
}

module.exports = { createEnrouteReview }
if (require.main===module) {
  const args = process.argv.slice(2)
  if (args.length && (args.length!==1 || args[0]!=='--stdin')) throw RangeError('Expected --stdin')
  const input = args.length?JSON.parse(readFileSync(0,'utf8')):require('./enroute-review.json')
  console.log(JSON.stringify(createEnrouteReview()(input),null,2))
}
