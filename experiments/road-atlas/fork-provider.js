'use strict'
// Private A5 comparison. The replacement issue and its clearance must
// both be present before commitment. A road bulletin still gates passage.
const { readFileSync } = require('node:fs')
const { isDeepStrictEqual } = require('node:util')
const { projection } = require('./source-clearance.js')
const { fixedPaths } = require('./fork-window.js')
const { createForkPolicy } = require('./fork-policy.js')

const schema = 'road-fork-provider/1'
const originalUs = 546000000
const changeUs = 600000000
const scenarios = ['outage','holiday','silence','disruption']
const branches = ['bridge','bypass']
const shape = (item,keys)=>item && typeof item==='object' && !Array.isArray(item) &&
  Object.keys(item).length===keys.length && keys.every(k=>Object.hasOwn(item,k))
const time = (t,start)=>Number.isSafeInteger(t) && t>=start && t<86400e6

function validate(input) {
  function packet(p,grant) {
    const keys=['issuedUs','receivedUs','case']
    if (grant) keys.push('basis','energyKWh')
    return p===null || (shape(p,keys) && [originalUs,changeUs].includes(p.issuedUs) &&
      time(p.receivedUs,p.issuedUs) && scenarios.includes(p.case) &&
      (!grant || (['both','one-only'].includes(p.basis) && [21,30].includes(p.energyKWh))))
  }
  if (!shape(input,['schema','synthetic','idleWatts','bridgeUs','bypassUs','body','clearance']) ||
      input.schema!==schema || input.synthetic!==true ||
      !Number.isInteger(input.idleWatts) || input.idleWatts<0 || input.idleWatts>3600 ||
      !branches.every(k=>input[k+'Us']===null || time(input[k+'Us'],changeUs)) ||
      !packet(input.body,false) || !packet(input.clearance,true))
    throw RangeError('Expected two synthetic road histories and a W3 replacement')
}

function authority({body,clearance},deadlineUs) {
  const wait = reason=>({reason,readyUs:null})
  if (!body || !clearance) return wait('missing-evidence')
  if (body.issuedUs!==changeUs || clearance.issuedUs!==changeUs) return wait('previous-issue')
  if (clearance.basis!=='one-only') return wait('withdrawn-basis')
  if (body.case!==clearance.case || clearance.energyKWh!==21) return wait('wrong-clearance')
  const readyUs = Math.max(body.receivedUs,clearance.receivedUs)
  if (readyUs>deadlineUs) return wait('expired-feed')
  const current = projection(body.case,21,clearance.basis)
  if (current.ranking[0]!=='Ost') return wait('upstream-'+current.reason.replaceAll('_','-'))
  return {reason:'current',readyUs,
    matchesOldBody:isDeepStrictEqual(current,projection('outage',21,'both'))}
}

// Only the new provider receipt stamps are rounded. The authority
// labels, road histories and simulator decision timer remain exact.
function rounded(input,planned,limit) {
  const windows=[input.body,input.clearance].map(p=>{
    const labelUs = Math.round(p.receivedUs/1000)*1000
    return {labelUs,firstUs:Math.max(changeUs,labelUs-500),lastUs:Math.min(86400e6-1,labelUs+499)}
  })
  const pairsBy=t=>windows.reduce((count,w)=>
    count*Math.max(0,Math.min(w.lastUs,t)-w.firstUs+1),1)
  const all=pairsBy(Infinity), unchanged=pairsBy(planned), feasible=pairsBy(limit)
  const nominal=Math.max(...windows.map(w=>w.labelUs))
  // Inspect one exact stamp after the fact. A separate local marker
  // may instead record when BOTH packets have matched the current issue.
  const joined = {firstUs:Math.max(...windows.map(w=>w.firstUs)),
    lastUs:Math.max(...windows.map(w=>w.lastUs))}
  function probe(w,other) {
    const size = w.lastUs-w.firstUs+1
    const early = Math.max(0,Math.min(w.lastUs,limit)-w.firstUs+1)
    const yes = !other || other.lastUs<=limit?early:0
    const no = other && other.firstUs>limit?size:size-early
    return {yes,no,open:size-yes-no}
  }
  const probes = {body:probe(windows[0],windows[1]),clearance:probe(windows[1],windows[0]),
    matched:probe(joined)}
  return {windows,all,unchanged,waitRequired:feasible-unchanged,noCommonRule:all-feasible,probes,
    labelsAsExact:nominal<=limit,verdict:feasible===all?'guaranteed':feasible?'ambiguous':'impossible'}
}

function createReview() {
  const {paths} = fixedPaths()
  const compare = createForkPolicy()
  if (paths.roadIssueUs!==changeUs) throw Error('Unexpected road issue')
  return function review(input) {
    validate(input)
    const {idleWatts} = input
    const histories = branches.map(clear=>({clear,receivedUs:input[clear+'Us']}))
    const road = compare({schema:'road-fork-policy/1',synthetic:true,idleWatts,histories})
    const forkUs = road.forkUs
    const provider = authority(input,paths.deadlineUs)
    const commonLimitUs = Math.min(...branches.map(k=>road.limits[k].lastForkUs))
    const planned = road.policy && Math.min(...road.policy.runs.map(r=>r.departedUs))
    const report = {schema,synthetic:true,provider,forkUs,commonLimitUs,
      roadOnly:{result:road.result,firstDepartureUs:planned,
        stale:planned!==null && (provider.readyUs===null || planned<provider.readyUs)},
      policy:null,rounded:null}
    if (provider.readyUs===null) return {...report,result:provider.reason}

    // If the branch were known, leaving immediately upon clearance is
    // earliest. Wait at its checkpoint only for any remaining road delay.
    const ready = Math.max(forkUs,provider.readyUs)
    function arrival({clear,receivedUs},departedUs) {
      if (receivedUs===null) return {clear,reason:'missing-bulletin'}
      const path=paths[clear]
      const reached=road.limits[clear].checkpointUs+departedUs-forkUs
      const passedUs=Math.max(reached,receivedUs)
      const waitUs=departedUs-forkUs+passedUs-reached
      const dockUs=path.dockUs+waitUs
      const remainingMilliWh=path.atDockMilliWh-Math.ceil(waitUs*idleWatts/3600000)
      const slackUs=paths.deadlineUs-dockUs
      const reason=slackUs<0?'late':remainingMilliWh<4000000?'below-reserve':'within-limits'
      return {clear,reason,departedUs,passedUs,dockUs,remainingMilliWh,slackUs}
    }
    report.knownBranch = histories.map(h=>arrival(h,ready))
    if (road.policy) report.rounded = rounded(input,planned,commonLimitUs)
    if (road.result==='infeasible-even-with-foresight') return {...report,result:road.result}
    if (ready>commonLimitUs) return {...report,result:'provider-too-late'}
    if (!road.policy) return {...report,result:road.result}

    // The provider reveals nothing about the road. Until both provider
    // packets arrive, suppress any earlier commitment but retain bulletins.
    const timeoutUs = Math.max(ready,road.policy.timeoutUs)
    const fallback = road.policy.fallback
    const runs = histories.map(h=>{
      const heard = h.receivedUs<=timeoutUs
      const depart = heard?Math.max(ready,h.receivedUs):timeoutUs
      const row = arrival(h,depart)
      if ((!heard && fallback!==h.clear) || row.reason!=='within-limits')
        throw Error('Replayed commitment failed')
      return {...row,heard}
    })
    return {...report,result:'certified',policy:{timeoutUs,fallback,runs}}
  }
}

function explain(review,fixture) {
  const after = review(fixture)
  const limit = after.commonLimitUs
  const onTime = review({...fixture,clearance:{...fixture.clearance,receivedUs:limit}})
  if (after.result!=='provider-too-late' || !onTime.policy || !after.provider.matchesOldBody ||
      !after.roadOnly.stale || after.knownBranch[1].slackUs!==-1 ||
      after.knownBranch[0].reason!=='within-limits' || !isDeepStrictEqual(after.rounded,onTime.rounded))
    throw Error('Das Rechenbeispiel hat sich geändert.')
  const {unchanged,waitRequired,noCommonRule,probes,windows} = after.rounded
  const us = t=>(t/1e6).toFixed(6).replace('.',',')
  return `Ost · Synthetisches Planspiel · Keine Fahranweisung
Bei Sekunde 600 fällt eine Quelle weg. Die neue Auswertung für
21 kWh sieht genauso aus wie die alte. Für die Weiterfahrt im Modell
brauchen wir die neue Meldung und ihre passende Freigabe.

Die Gabelung ist bei ${us(after.forkUs)} s erreicht.
Die Meldung kommt bei ${us(fixture.body.receivedUs)} s.
Allein nach Straßendaten fiele die Wahl bei ${us(after.roadOnly.firstDepartureUs)} s.
Zu diesem Zeitpunkt fehlt noch die Freigabe.

Freigabe bei ${us(limit)} s · Beide Abläufe bleiben möglich.
Der Umweg erreicht den Ladepunkt bei ${us(onTime.policy.runs[1].dockUs)} s.
Freigabe bei ${us(limit+1)} s · Der Umweg verpasst die Frist um 1 µs.
Nur der Brückenablauf hält sie noch ein.

Beide Ausdrucke zeigen für Meldung und Freigabe jeweils ${us(windows[0].labelUs).slice(0,-3)} s.
Unter einer Million möglicher Zeitpaare erlauben ${unchanged} die bisherige
Wahlzeit. In ${waitRequired} Fällen hilft Warten. In ${noCommonRule} Fällen gibt
es keine gemeinsame Regel mehr. Das sind keine Wahrscheinlichkeiten.

Welche Zeit sollte das Labor aufbewahren?
Die genaue Empfangszeit der Meldung allein lässt ${probes.body.open} Werte offen,
die der Freigabe allein ebenfalls ${probes.clearance.open}. Vermerkt das Labor,
wann beide zur neuen Ausgabe passen, klärt ein Zeitstempel jeden Fall.
Die Prüfung der Quelle bleibt dafür Voraussetzung.`
}

module.exports={createReview}
if (require.main===module) {
  const args=process.argv.slice(2)
  if (args.length && (args.length!==1 || !['--stdin','--bericht'].includes(args[0]))) {
    console.error('Bitte ohne Option, mit --bericht oder mit --stdin starten.')
    process.exitCode=2
  } else {
    const sample=require('./fork-provider.json')
    const review=createReview()
    const result=args[0]==='--bericht'?explain(review,sample):
      JSON.stringify(review(args.length?JSON.parse(readFileSync(0,'utf8')):sample),null,2)
    console.log(result)
  }
}
