'use strict'
// Synthetic pre-departure decisions. Only the issue schedule is known in advance.
const { readFileSync } = require('node:fs')
const { loadStudy } = require('./incident.js')
const bodies = require('./fleet-samples.js')

function shape(value, keys) {
  return value && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).length === keys.length && keys.every(k => Object.hasOwn(value,k))
}

function validate(input) {
  const second = s => Number.isSafeInteger(s) && s >= 0 && s < 86400
  const times = xs => Array.isArray(xs) && xs.length > 0 && xs.length <= 64 &&
    Array.from(xs).every((x,i) => second(x) && (!i || xs[i-1] < x))
  if (!shape(input,['schema','synthetic','schedule','queries','messages']) ||
      input.schema !== 'road-incident-timing/1' || input.synthetic !== true ||
      !times(input.schedule) || !times(input.queries) ||
      !Array.isArray(input.messages) || input.messages.length > 256)
    throw RangeError('Expected a bounded synthetic issue schedule and decision times')
  for (const m of input.messages) {
    if (!shape(m,['issued','received','source','value']) || !input.schedule.includes(m.issued) ||
        !second(m.received) || m.received < m.issued || typeof m.value !== 'string' ||
        !(m.source === 'feed' && Object.hasOwn(bodies,m.value) ||
          m.source === 'road' && ['closed','open'].includes(m.value)))
      throw RangeError('Unexpected message or impossible delivery time')
  }
}

// Each source publishes a complete replacement. An old correction cannot supersede a newer issue.
// Conflicts affect only decisions at or after their actual receipt.
function latest(messages, source, age) {
  const visible = messages.filter(m => m.source === source && m.received <= age)
  if (!visible.length) return null
  const issued = Math.max(...visible.map(m => m.issued))
  const batch = visible.filter(m => m.issued === issued)
  const arrivals = batch.sort((a,b) => a.received - b.received)
  const first = arrivals[0]
  const conflict = arrivals.find(m => m.value !== first.value)
  return {issued, firstReceived:first.received, delayS:first.received - issued,
    value:conflict ? null : first.value, conflictedAt:conflict?.received ?? null}
}

// Called only for a validated input and one of its scheduled queries.
function evidenceAt(input,age) {
  const expected = input.schedule.filter(t => t <= age).at(-1) ?? null
  const feed = latest(input.messages,'feed',age)
  const road = latest(input.messages,'road',age)
  const frame = {age,expected,feed,road}
  if (expected === null)
    return {...frame, selected:null, reason:'before-first-issue'}
  const waiting = ['feed','road'].filter(k => frame[k]?.issued !== expected)
  if ([feed,road].some(row => row && row.conflictedAt !== null))
    return {...frame, selected:null, reason:'conflicting-evidence', waiting}
  return waiting.length ? {...frame, selected:null, reason:'awaiting-evidence', waiting} : frame
}

function createTimingReplay() {
  const {roads,plan,way} = loadStudy()
  const crosses = run => [...run.inbound.sections,...run.outbound.sections]
    .some(i => roads.edges[i][2] === way)

  function compare(age, feed, road) {
    // All four frozen W3 bodies retain the original midnight cutoff.
    const trip = plan(bodies[feed.value],age,road.value === 'closed')
    const winner = trip.alternatives.find(a => a.reason === 'selected')
    return {selected:trip.selected, reason:trip.reason, ttl:trip.ttl,
      usesBridge:winner ? crosses(winner.fast) : null,
      alternatives:trip.alternatives.map(a => ({stop:a.stop, reason:a.reason,
        ageAtDock:a.ageAtDock ?? null}))}
  }

  return function replay(input) {
    validate(input)
    const history = input.queries.map(age => {
      const frame = evidenceAt(input,age)
      const {feed,road} = frame
      // Record only the error a carry-forward rule would make, never a fallback route.
      if (frame.reason === 'awaiting-evidence' && feed && road) {
        const stale = compare(age,feed,road)
        frame.discardedCarryForward = {wouldSelect:stale.selected, usesBridge:stale.usesBridge}
      }
      return frame.reason ? frame : {...frame, ...compare(age,feed,road)}
    })
    return {schema:input.schema, synthetic:true, asOf:bodies.holiday.as_of_exclusive,
      fictionalBridgeWay:way, history}
  }
}

module.exports = { createTimingReplay, validate, evidenceAt }
if (require.main === module) {
  const args = process.argv.slice(2)
  if (args.length && (args.length !== 1 || args[0] !== '--stdin')) throw RangeError('Expected --stdin')
  const input = args.length ? JSON.parse(readFileSync(0,'utf8')) : require('./incident-timing.json')
  console.log(JSON.stringify(createTimingReplay()(input),null,2))
}
