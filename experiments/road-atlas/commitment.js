'use strict'
// Offline, synthetic repeat decisions before departure. No choices carry forward.
const { readFileSync } = require('node:fs')
const { loadStudy } = require('./incident.js')
const { validate, evidenceAt } = require('./incident-timing.js')
const bodies = require('./fleet-samples.js')

function check(input) {
  const shape = (o,keys) => o && typeof o === 'object' && !Array.isArray(o) &&
    Object.keys(o).length === keys.length && keys.every(k => Object.hasOwn(o,k))
  const whole = (n,max) => Number.isSafeInteger(n) && n >= 0 && n <= max
  if (!shape(input,['feedThroughUs','initialMilliWh','roadThroughS','schema',
                    'synthetic','timing','withdrawnAtS']) ||
      input.schema !== 'road-commitment/1' || input.synthetic !== true ||
      !whole(input.initialMilliWh,30000000) || !whole(input.feedThroughUs,900000000) ||
      !whole(input.roadThroughS,86399) || !shape(input.withdrawnAtS,['feed','road']) ||
      !Object.values(input.withdrawnAtS).every(t => t === null || whole(t,86399)))
    throw RangeError('Expected synthetic energy, expiry and withdrawal limits')
  validate(input.timing)
}

function createCommitment() {
  const {roads,plan,way} = loadStudy()
  return function replay(input) {
    check(input)
    const {initialMilliWh,feedThroughUs,roadThroughS,withdrawnAtS,timing} = input
    const history = timing.queries.map(age => {
      const hold = reason => ({age,selected:null,reason})
      // Withdrawal takes precedence over same-second arrivals. No diagnostic
      // carry-forward or earlier comparison is exposed on a suspended channel.
      for (const source of ['feed','road']) {
        const at = withdrawnAtS[source]
        if (at !== null && at <= age) return hold('withdrawn-'+source)
      }
      if (age > roadThroughS) return hold('expired-road')
      if (age*1e6 > feedThroughUs) return hold('expired-feed')
      const frame = evidenceAt(timing,age)
      if (frame.reason) return hold(frame.reason)
      const closed = frame.road.value === 'closed'
      const result = plan(bodies[frame.feed.value],age,closed,{initialMilliWh,feedThroughUs})
      const alternatives = result.alternatives.map(row => {
        const {stop,reason,fast,ageAtDock} = row
        if (!fast) return {stop,reason}
        return {stop,reason,ageAtDock,connector:row.connector.kind,arrivalS:[row.min,row.max],
          roadMeters:fast.inbound.meters,atDockKWh:fast.atDockKWh,
          bridgeInbound:fast.inbound.sections.some(i => roads.edges[i][2] === way)}
      })
      return {age,issue:frame.expected,closed,selected:result.selected,reason:result.reason,alternatives}
    })
    return {schema:input.schema,synthetic:true,asOf:bodies.holiday.as_of_exclusive,history}
  }
}

module.exports = { createCommitment }
if (require.main === module) {
  const args = process.argv.slice(2)
  if (args.length && (args.length !== 1 || args[0] !== '--stdin')) throw RangeError('Expected --stdin')
  const input = args.length ? JSON.parse(readFileSync(0,'utf8')) : require('./commitment.json')
  console.log(JSON.stringify(createCommitment()(input),null,2))
}
