'use strict'
// Replay source events before departure. A bridge is a fictional role for one road.
const { readFileSync } = require('node:fs')
const path = require('node:path')
const { isDeepStrictEqual } = require('node:util')
const { createHash } = require('node:crypto')
const { study } = require('./fleet-routes.js')
const bodies = require('./fleet-samples.js')
const WAY = 4818690

function requireFact(ok, text) {
  if (!ok) throw new RangeError(text)
}
function shape(row, fields) {
  return row && typeof row === 'object' && !Array.isArray(row) &&
    Object.keys(row).sort().join(',') === fields
}

function ordered(source) {
  requireFact(shape(source, 'events,schema,synthetic') &&
    source.synthetic === true && source.schema === 'road-incident/1' &&
    Array.isArray(source.events) && source.events.length > 0 && source.events.length <= 64,
    'Unknown simulation')
  const rows = new Map()
  for (const e of source.events) {
    requireFact(shape(e, 'age,kind,seq,value') &&
      Number.isSafeInteger(e.seq) && e.seq > 0 && Number.isSafeInteger(e.age) &&
      e.age >= 0 && e.age < 86400, 'Invalid time or sequence')
    requireFact((e.kind === 'feed' && typeof e.value === 'string' && Object.hasOwn(bodies,e.value)) ||
      (e.kind === 'bridge' && ['closed','open'].includes(e.value)), 'Unknown observation')
    requireFact(!rows.has(e.seq) || isDeepStrictEqual(e, rows.get(e.seq)), 'Conflicting observation')
    rows.set(e.seq,e)
  }
  const events = [...rows.values()].sort((a,b) => a.seq-b.seq)
  requireFact(events[0].kind === 'feed' &&
    events.every((e,i) => e.seq === i+1 && (!i || e.age >= events[i-1].age)), 'Incomplete history')
  return events
}

function pinned(name, digest) {
  const raw = readFileSync(path.join(__dirname,name))
  requireFact(createHash('sha256').update(raw).digest('hex') === digest, 'Unexpected fixture')
  return raw.toString('utf8')
}

function loadStudy() {
  const raw = pinned('karlsruhe.js','c90b0633fee6618c1629ba393d6ca18bf7669aa0f34bd4293ca4a02eacbb82d1')
  pinned('fleet-samples.js','9590a779c058247737bbc62df9d173e365eadc472eda08dec9e1f5ecd8b05215')
  const roads = JSON.parse(raw.trim().replace(/^const region = /,'').replace(/;$/,''))
  return {roads, plan:study(roads), way:WAY}
}

function createReplay() {
  const {roads,plan} = loadStudy()
  function sections(run) {
    return [...run.inbound.sections,...run.outbound.sections]
  }
  const crosses = run => sections(run).some(i => roads.edges[i][2] === WAY)
  function step(event, feed, closed) {
    const trip = plan(bodies[feed],event.age,closed)
    const winner = trip.alternatives.find(a => a.reason === 'selected')
    const reasons = Object.fromEntries(trip.alternatives.map(a => [a.stop,a.reason]))
    if (closed) {
      for (const row of trip.alternatives) {
        if (row.fast) requireFact(!crosses(row.fast) && !crosses(row.slow), 'Closed road used')
      }
    }
    const result = {seq:event.seq, age:event.age, feed, closed,
      selected:trip.selected, reason:trip.reason, reasons}
    if (!winner) return result
    const route = sections(winner.fast)
    return {...result, fromOriginS:[winner.min,winner.max],
      travelS:[winner.fast.seconds,winner.slow.seconds],
      usesBridge:crosses(winner.fast), sections:route}
  }
  return function replay(source) {
    const events = ordered(source)
    let feed, closed = false
    const history = events.map(e => {
      if (e.kind === 'feed') feed = e.value
      else closed = e.value === 'closed'
      return step(e,feed,closed)
    })
    const last = history.at(-1)
    // Keep the observation and time fixed when estimating just the closure effect.
    const control = closed ? step(events.at(-1),feed,false) : null
    const delayS = control && control.selected && control.selected === last.selected ?
      last.travelS[0]-control.travelS[0] : null
    return {schema:source.schema, synthetic:true, asOf:bodies[feed].as_of_exclusive,
      fictionalBridgeWay:WAY, history, openControl:control, nominalDelayS:delayS}
  }
}
module.exports = { createReplay, ordered, loadStudy }
if (require.main === module) {
  const args = process.argv.slice(2)
  requireFact(!args.length || (args.length === 1 && args[0] === '--stdin'), 'Expected --stdin')
  const source = args.length ? JSON.parse(readFileSync(0,'utf8')) : require('./incident.json')
  console.log(JSON.stringify(createReplay()(source), null, 2))
}
