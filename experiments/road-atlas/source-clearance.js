'use strict'
// Separate offline exercise. The W3 body has no permission ledger. A
// clearance names the synthetic supplier set used for that exact issue.
const { readFileSync } = require('node:fs')
const { loadStudy } = require('./incident.js')
const { evidenceAt, validate } = require('./incident-timing.js')
const { experiment } = require('./departures.js')

const sources = ['sim:catalog','sim:one','sim:two']
const basis = ['both','one-only']
const cases = ['holiday','silence','outage','disruption']
const links = [
  ['West',324,60,60,0],['Mitte',2713,180,180,120],['Ost',5026,150,120,60]
]
function check(input) {
  const shape = (obj,keys) => obj && typeof obj==='object' && !Array.isArray(obj) &&
    Object.keys(obj).length===keys.length && keys.every(k=>Object.hasOwn(obj,k))
  const second = n => Number.isSafeInteger(n) && n>=0 && n<86400
  if (!shape(input,['schema','synthetic','energyKWh','timing','withdrawnAtS','clearances']) ||
      input.schema!=='road-source-clearance/1' || input.synthetic!==true ||
      ![21,30].includes(input.energyKWh) || !shape(input.withdrawnAtS,sources) ||
      !Object.values(input.withdrawnAtS).every(t=>t===null || second(t)) ||
      !Array.isArray(input.clearances) || input.clearances.length>256)
    throw RangeError('Expected synthetic source clearance exercise')
  validate(input.timing)
  for (const c of input.clearances) {
    if (!shape(c,['issued','received','basis','case','energyKWh']) ||
        !input.timing.schedule.includes(c.issued) || !cases.includes(c.case) ||
        ![21,30].includes(c.energyKWh) ||
        !second(c.received) || c.received<c.issued || !basis.includes(c.basis))
      throw RangeError('Invalid synthetic clearance')
  }
}

// Reconstruct the W3 fields used here from the fictional week. Only the
// holiday comparison uses the six extra hours supplied by sim:two.
function projection(name,energy,grant) {
  if (!cases.includes(name) ||
      ![21,30].includes(energy) || !basis.includes(grant)) throw RangeError('Unknown case')
  const alternatives = links.map(([stop,,link,power,queue])=>{
    let state='free', measured=168
    if (stop==='Mitte') {
      if (name==='holiday') measured=grant==='both'?162:156
      else if (name==='silence') { state='silence'; measured=120 }
      else state='outage'
    } else if (stop==='Ost' && name==='disruption') state='congestion'
    const coverage=measured/168, eligibility=coverage<0.8?'insufficient':state
    const row={stop,state,coverage,eligibility}
    if (eligibility!=='free') return row
    const delay_s=link*2+queue, nominal_s=delay_s+3600*energy/power
    const uncertainty_s=Math.ceil(1800*(168-measured)/168)
    return {...row,available_kw:power,delay_s,nominal_s,uncertainty_s,
      conservative_s:nominal_s+uncertainty_s}
  })
  const free=alternatives.filter(r=>r.eligibility==='free').sort((a,b)=>a.nominal_s-b.nominal_s)
  const reason=alternatives.some(r=>r.eligibility==='insufficient')?'missing_evidence':
    free.length<2?'too_few_free':free.some((r,i)=>i && free[i-1].conservative_s>=r.nominal_s)?
      'overlap':'separated'
  return {reason,ranking:reason==='separated'?free.map(r=>r.stop):[],alternatives}
}

function createReplay() {
  const {roads,way}=loadStudy()
  const model=experiment(roads)
  return function replay(input) {
    check(input)
    const {energyKWh,timing,withdrawnAtS,clearances}=input
    const history=timing.queries.map(age=>{
      const hold=reason=>({age,selected:null,reason})
      const lost=source=>withdrawnAtS[source]!==null && withdrawnAtS[source]<=age
      if (lost('sim:catalog')) return hold('missing-reference-permission')
      if (lost('sim:one')) return hold('missing-primary-permission')
      if (age>900) return hold('stale-at-start')
      const frame=evidenceAt(timing,age)
      if (frame.reason) return hold(frame.reason)
      const issue=frame.expected
      const grant=lost('sim:two')?'one-only':'both'
      // The clearance for an old issue cannot validate a new body. A late
      // receipt cannot repair a body computed before withdrawal either.
      if (grant==='one-only' && issue<withdrawnAtS['sim:two']) return hold('withdrawn-basis')
      const current=clearances.filter(c=>c.issued===issue && c.received<=age)
      const seen=new Set(current.map(c=>[c.case,c.energyKWh,c.basis].join('/')))
      if (!seen.size) return hold('awaiting-clearance')
      if (seen.size>1) return hold('conflicting-clearance')
      if (!seen.has([frame.feed.value,energyKWh,grant].join('/'))) return hold('wrong-basis')
      const feed=projection(frame.feed.value,energyKWh,grant)
      const closed=frame.road.value==='closed'
      const alternatives=feed.alternatives.map((row,i)=>{
        const {stop,eligibility,uncertainty_s}=row
        if (eligibility!=='free') return {stop,reason:eligibility}
        const [,node,eachWaySeconds,powerKW,queue]=links[i]
        const drive=queueSeconds=>model.addEnergy({
          from:2644,to:6256,day:6,start:age,wet:false,flip:null,closures:closed?[way]:[],
          capacityKWh:60,initialKWh:18,reserveKWh:4,whPerKm:200,curve:[[1,180]],
          stop:{kind:'synthetic-connector',node,eachWaySeconds,eachWayMeters:80,powerKW},
          queueSeconds
        },900-age,energyKWh)
        const fast=drive(queue),slow=drive(queue+uncertainty_s)
        if (!fast.inbound || !slow.inbound) return {stop,reason:fast.reason||slow.reason}
        if (fast.inbound.sections.join()!==slow.inbound.sections.join())
          return {stop,reason:'different-approaches'}
        return {stop,reason:'unranked',uncertaintyS:uncertainty_s,arrivalS:[fast.arrival,slow.arrival]}
      })
      const eligible=alternatives.filter(a=>a.arrivalS).sort((a,b)=>a.arrivalS[0]-b.arrivalS[0])
      // A local time advantage can never reverse an upstream abstention.
      const reason=!feed.ranking.length?'upstream-'+feed.reason.replaceAll('_','-'):
        alternatives.some(a=>['search-limit','different-approaches'].includes(a.reason))?'incomplete-search':
        eligible.length<2?'too-few-routes':
        eligible[0].arrivalS[1]>=eligible[1].arrivalS[0]?'route-overlap':'separated'
      const selected=reason==='separated'?eligible[0].stop:null
      if (selected) for (const row of eligible) row.reason=row.stop===selected?'selected':'later'
      return {age,issue,grant,closed,selected,reason,alternatives}
    })
    return {schema:input.schema,synthetic:true,energyKWh,history}
  }
}

module.exports={projection,createReplay}
if (require.main===module) {
  const args=process.argv.slice(2)
  if (args.length && (args.length!==1 || args[0]!=='--stdin')) throw RangeError('Expected --stdin')
  const input=args.length?JSON.parse(readFileSync(0,'utf8')):require('./source-clearance.json')
  console.log(JSON.stringify(createReplay()(input),null,2))
}
