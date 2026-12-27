'use strict'
// Offline comparison only. Source permission and a reviewed trip are separate.
const { readFileSync } = require('node:fs')
const { isDeepStrictEqual } = require('node:util')
const { loadStudy } = require('./incident.js')
const { evidenceAt } = require('./incident-timing.js')
const { createReplay, projection } = require('./source-clearance.js')
const { experiment } = require('./departures.js')
const { holiday } = require('./fleet-samples.js')

const schema = 'road-route-review/1'
const links = {West:[324,60], Mitte:[2713,180], Ost:[5026,150]}
const hold = reason => ({schema,synthetic:true,selected:null,reason})

function validate(request) {
  const fields = ['schema','synthetic','source','from','to','initialMilliWh','feedThroughUs',
    'roadThroughS','roadWithdrawnAtS']
  const whole = (n,max) => Number.isSafeInteger(n) && n>=0 && n<=max
  if (!request || Object.keys(request).length!==fields.length ||
      !fields.every(k=>Object.hasOwn(request,k)) || request.schema!==schema ||
      request.synthetic!==true || ![2644,5026].includes(request.from) ||
      ![6256,2644].includes(request.to) || request.from===request.to ||
      !whole(request.initialMilliWh,30000000) || !whole(request.feedThroughUs,900000000) ||
      !whole(request.roadThroughS,86399) ||
      !(request.roadWithdrawnAtS===null || whole(request.roadWithdrawnAtS,86399)) ||
      !Array.isArray(request.source?.timing?.queries) || request.source.timing.queries.length!==1 ||
      !whole(request.source.timing.queries[0],86399))
    throw RangeError('Expected one synthetic route review')
}

function createReview() {
  const sourceReplay = createReplay()
  const {roads,way} = loadStudy()
  const model = experiment(roads)

  function prepare(request) {
    validate(request)
    const {source,from,to,initialMilliWh,feedThroughUs,roadThroughS,roadWithdrawnAtS} = request
    const [age] = source.timing.queries
    if (roadWithdrawnAtS!==null && age>=roadWithdrawnAtS) return hold('withdrawn-road')
    if (age>roadThroughS) return hold('expired-road')
    if (age*1e6>feedThroughUs) return hold('expired-feed')
    // The existing source replay validates the issue and clearance. Its road
    // choice assumes a fixed origin, reserve and horizon. Never copy that choice.
    const [frame] = sourceReplay(source).history
    if (!frame.alternatives) return hold(frame.reason)
    const {issue,grant,closed} = frame
    const {road,feed} = evidenceAt(source.timing,age)
    const {energyKWh} = source
    const clearedAt = Math.min(...source.clearances.filter(c=>c.issued===issue && c.received<=age)
      .map(c=>c.received))
    const twoWithdrawnAtS = grant==='one-only'?source.withdrawnAtS['sim:two']:null
    const context = {age,issue,case:feed.value,grant,twoWithdrawnAtS,closed,energyKWh,from,to,
      initialMilliWh,feedThroughUs,roadThroughS,roadReceived:road.firstReceived,
      feedReceived:feed.firstReceived,clearedAt,asOf:holiday.as_of_exclusive,roadSha256:roads.sha256}
    const body = projection(feed.value,energyKWh,grant)
    if (!body.ranking.length) return hold('upstream-'+body.reason.replaceAll('_','-'))
    const dockBy = (feedThroughUs-age*1e6)/1e6
    const alternatives = body.alternatives.map(row=>{
      const {stop,eligibility} = row
      if (eligibility!=='free') return {stop,reason:eligibility}
      const [node,eachWaySeconds] = links[stop]
      const connector = {kind:'synthetic-connector',node,eachWaySeconds,eachWayMeters:80,
        powerKW:row.available_kw}
      const drive = extra => model.addEnergy({
        from,to,start:age,day:6,wet:false,flip:null,closures:closed?[way]:[],
        capacityKWh:60,initialKWh:initialMilliWh/1e6,reserveKWh:4,whPerKm:200,curve:[[1,180]],
        queueSeconds:row.delay_s-2*eachWaySeconds+extra,stop:connector
      },dockBy,energyKWh)
      const fast = drive(0), slow = drive(row.uncertainty_s)
      if (!fast.inbound || !slow.inbound) return {stop,reason:fast.reason||slow.reason}
      if (!isDeepStrictEqual(fast.inbound.sections,slow.inbound.sections))
        return {stop,reason:'different-approaches'}
      return {stop,reason:'candidate',connector,atDockKWh:fast.atDockKWh,
        ageAtDock:Math.min(age+fast.inbound.seconds+eachWaySeconds,feedThroughUs/1e6),
        arrivalS:[fast.arrival,slow.arrival],inbound:fast.inbound.sections,
        outbound:[fast.outbound.sections,slow.outbound.sections]}
    })
    // A fresh, permitted review can explain a failed comparison without
    // exposing any path. Verification never returns an old explanation.
    const explain = reason => ({...hold(reason),alternatives:alternatives.map(row=>
      row.arrivalS?{stop:row.stop,reason:'unranked',arrivalS:row.arrivalS}:
        {stop:row.stop,reason:row.reason})})
    if (alternatives.some(x=>['search-limit','different-approaches'].includes(x.reason)))
      return explain('incomplete-search')
    const eligible = alternatives.filter(x=>x.arrivalS)
    if (eligible.length<2) return explain('too-few-routes')
    const first = eligible.find(a=>eligible.every(b=>a===b || a.arrivalS[1]<b.arrivalS[0]))
    if (!first) return explain('route-overlap')
    for (const row of eligible) row.reason=row===first?'selected':'later'
    return {schema,synthetic:true,context,selected:first.stop,reason:'separated',alternatives}
  }

  function verify(request,reviewed) {
    const now = prepare(request)
    if (!now.selected) return hold(now.reason)
    if (!reviewed) return hold('missing-review')
    if (!isDeepStrictEqual(now.context,reviewed.context)) return hold('changed-context')
    if (!isDeepStrictEqual(now,reviewed)) return hold('changed-comparison')
    return now
  }
  return {prepare,verify}
}

module.exports = { createReview }
if (require.main===module) {
  const {prepare,verify} = createReview()
  const args = process.argv.slice(2)
  if (args.length!==1 || !['--prepare','--verify'].includes(args[0]))
    throw RangeError('Expected --prepare or --verify with JSON on stdin')
  const input = JSON.parse(readFileSync(0,'utf8'))
  const result = args[0]==='--prepare'?prepare(input):verify(input.request,input.reviewed)
  console.log(JSON.stringify(result,null,2))
}
