'use strict'
// Private dispatcher exercise. A hidden period stays fixed within one trial.
// A reading is due at the checkpoint. No device or navigation integration.
const { readFileSync } = require('node:fs')
const { createReview } = require('./fork-provider')
const provider = require('./fork-provider.json')
const [early,,late] = require('./fork-dock.json').histories
const error = 10
const delay = 20
const timing = new WeakMap()

function envelope() {
  const review = createReview()
  // The desk checked the pair at one of three exact instants. A separate
  // timer operator learns only the range. No other clock reveals the start.
  const routes = [49,50,51].map(offset => {
    const receivedUs = provider.bridgeUs + offset
    const answer = review({...provider,body:{...provider.body,receivedUs},
      clearance:{...provider.clearance,receivedUs}})
    const route = answer.policy?.runs.find(r => r.clear === 'bypass')
    if (answer.result !== 'certified' || provider.idleWatts !== 0 ||
        route?.departedUs !== receivedUs || route.dockUs+route.slackUs !== 900000000)
      throw Error('Expected the fixed synthetic bypass')
    return route
  })
  // Both losses are possible. Authorization resumes at the first replacement
  // and ends just before the second loss. All intermediate delays are possible.
  if (early.lostUs > Math.min(...routes.map(r => r.dockUs)) || late.restoredUs !== null)
    throw Error('Unexpected permission history')
  const first = Math.max(...routes.map(r => early.restoredUs-r.dockUs+error))
  const last = Math.min(...routes.map(r => Math.min(r.slackUs,late.lostUs-1-r.dockUs)-error-delay))
  if (first !== 61 || last !== 118) throw Error('Check the dispatch window')
  return {first,last,earliest:routes[0].dockUs,latest:routes.at(-1).dockUs}
}

// For one answer, intersect all compatible intervals of pulse indices.
// Inconsistent observations retain two concrete bounds, never a partial table.
function table(states, width) {
  const bands = []
  for (const s of states) {
    const index = width ? Math.floor(s.phase/width) : 0
    const row = bands[index] ??= {need:s,limit:s}
    if (s.lo > row.need.lo) row.need=s
    if (s.hi < row.limit.hi) row.limit=s
  }
  const plan = []
  for (const [answer,{need,limit}] of bands.entries()) {
    if (need.lo > limit.hi) return {conflict:{answer,
      needs:{periodUs:need.period,phaseUs:need.phase,minTick:need.lo},
      allows:{periodUs:limit.period,phaseUs:limit.phase,maxTick:limit.hi}}}
    const previous = plan.at(-1)
    if (previous?.tick === need.lo) previous.lastAnswer=answer
    else plan.push({firstAnswer:answer,lastAnswer:answer,tick:need.lo})
  }
  return {plan}
}

function alternative(states, start, latest) {
  // A single state can fail even with every parameter revealed.
  const missing = states.find(s => s.lo>s.hi && s.phase+s.hi*s.period-error===latest)
  if (missing) return {kind:'none',latestCalibratedUs:latest,periodUs:missing.period,phaseUs:missing.phase,
    nextNominalUs:missing.phase+(missing.hi+1)*missing.period}
  const exact = table(states,1)
  if (exact.plan) return {kind:'phase',bands:exact.plan}
  // A calibrated observer can see both period and phase in advance. Pick
  // the smallest remaining upper endpoint. The intervals forcing these
  // choices are disjoint, hence fewer distinct replies cannot suffice.
  const ticks = []
  for (const s of [...states].sort((a,b) => a.hi-b.hi)) {
    if (!ticks.length || s.lo > ticks.at(-1)) ticks.push(s.hi)
  }
  return {kind:'calibrated',ticks,thresholdUs:start,phaseConflict:exact.conflict}
}

function freeze(row) {
  for (const value of Object.values(row)) if (value && typeof value==='object') freeze(value)
  return Object.freeze(row)
}

function createShift() {
  const clock = envelope()
  const {first,last} = clock
  return function inspect(input) {
    const keys = ['synthetic','lowUs','highUs','widthUs','readyUs']
    if (!input || !Object.hasOwn(input,'synthetic') || input.synthetic !== true ||
        Object.keys(input).length !== keys.length ||
        !keys.slice(1).every(k => Object.hasOwn(input,k) && Number.isSafeInteger(input[k])))
      throw RangeError('Expected one synthetic shift')
    const {lowUs,highUs,widthUs,readyUs} = input
    if (lowUs<31 || lowUs>highUs || highUs>58 || widthUs<0 || widthUs>58 || readyUs<0 || readyUs>300)
      throw RangeError('Check period, observation and timing')
    const states = []
    const start = Math.max(first,readyUs+error)
    let latest = Infinity
    for (let phase=0;phase<highUs;phase++) {
      for (let period=Math.max(lowUs,phase+1);period<=highUs;period++) {
        const lo = Math.ceil((start-phase)/period)
        const hi = Math.floor((last-phase)/period)
        states.push({phase,period,lo,hi})
        latest = Math.min(latest,phase+hi*period-error)
      }
    }
    const observed = table(states,widthUs)
    // An unconditional choice can be made before asking for a reading.
    const blind = table(states.map(s=>({...s,lo:Math.ceil((first-s.phase)/s.period)})),0)
    const result = {...input,supported:!!observed.plan,...observed}
    if (blind.plan) Object.assign(result,{decision:'immediate',tick:blind.plan[0].tick})
    else if (observed.plan) result.decision='read'
    else Object.assign(result,{decision:'withhold',alternative:alternative(states,start,latest)})
    timing.set(result,clock)
    return freeze(result)
  }
}

// Input is an answer number, not a phase estimate. The budget includes
// all processing before the operator can act. Never reuse an alternate plan.
function answer(result, index, elapsed, through=index) {
  if (!timing.has(result) || result.decision !== 'read' ||
      ![index,elapsed,through].every(Number.isSafeInteger) ||
      through<index || elapsed<0 || elapsed>result.readyUs) return null
  return result.plan.find(b=>b.firstAnswer<=index && through<=b.lastAnswer)?.tick ?? null
}

// Earliest and latest arrivals across all states consistent with the reply.
// A large phase can exclude the shorter periods.
function arrival(r, tick, reply) {
  const {earliest,latest} = timing.get(r)
  const first = reply ? reply[0]*r.widthUs : 0
  const last = reply ? Math.min((1+(reply[2]??reply[0]))*r.widthUs,r.highUs)-1 : r.highUs-1
  const min = earliest+first+tick*Math.max(first+1,r.lowUs)-error
  const max = latest+last+tick*r.highUs+error+delay
  if (min<early.restoredUs || max>=late.lostUs) throw Error('Outside the common dock window')
  const origin=early.lostUs
  return 'Ab '+(origin/1e6).toFixed(6).replace('.',',')+' s liegt die Ankunft bei +'+(min-origin)+
    ' bis +'+(max-origin)+' µs. Zulässig sind +'+(early.restoredUs-origin)+' bis +'+(late.lostUs-1-origin)+' µs.'
}

function bandText(rows,unit) {
  return rows.map(({firstAnswer:a,lastAnswer:b,tick})=>
    unit+' '+(a===b ? a : a+'–'+b)+' → Impuls '+tick)
}

function card(r, reply) {
  const lines = [
    'Ost · Synthetisches Planspiel · Keine Fahranweisung',
    'Umweg festgelegt. Beide möglichen Freigabeverläufe müssen passen.',
    'Takt '+r.lowUs+'–'+r.highUs+' µs · Zeitfehler ±10 µs · Zusatzdauer 0–20 µs',
    'Der erste Impuls ab Ankunft am Prüfpunkt hat Nummer 0.'
  ]
  if (!timing.has(r)) throw Error('Expected the original rehearsal')
  if (reply) {
    const tick = [2,3].includes(reply.length) ? answer(r,...reply) : null
    if (tick===null) lines.push('Keine Zusage. Diese Antwort ist nicht verwendbar.')
    else {
      const group = reply[2]===undefined ? String(reply[0]) : reply[0]+'–'+reply[2]
      lines.push('Gruppe '+group+' nach '+reply[1]+' µs · Im Modell passt Impuls '+tick+'.',
        arrival(r,tick,reply))
    }
  } else if (r.decision==='immediate') {
    lines.push('Keine Messung nötig. Im Modell passt Impuls '+r.tick+' für alle Fälle.',arrival(r,r.tick))
  } else {
    lines.push(r.widthUs ? 'Messbereich '+r.widthUs+' µs je Gruppe, beginnend bei 0.' : 'Keine Angabe zum Versatz.',
      'Antwort spätestens nach '+r.readyUs+' µs ab Ankunft. Bei Verspätung keine Zusage.')
    if (r.decision==='read') {
      lines.push('Versatz durch '+r.widthUs+' teilen und abrunden. Erst nach der Messung entscheiden.',
        ...bandText(r.plan,'Gruppe'))
    } else {
      const {answer:i,needs:a,allows:b} = r.conflict
      lines.push('Keine Zusage mit dieser Messung.',
        'Gruppe '+i+' kann zwei verschiedene Anforderungen bedeuten.',
        'Takt '+a.periodUs+' und Versatz '+a.phaseUs+' µs erfordern mindestens Nummer '+a.minTick+'.',
        'Takt '+b.periodUs+' und Versatz '+b.phaseUs+' µs erlauben höchstens Nummer '+b.maxTick+'.')
      const alt = r.alternative
      if (alt.kind==='none') {
        lines.push('Auch die genaue Kenntnis beider Werte reicht dann nicht.',
          'Bei Takt '+alt.periodUs+' und Versatz '+alt.phaseUs+' µs kann der letzte passende Impuls schon nach '+
          alt.latestCalibratedUs+' µs auslösen.',
          'Die nächste Sollzeit liegt bei '+alt.nextNominalUs+' µs, nach der Grenze von 118 µs.',
          'Neu planen. Ist die frühere Antwort nicht möglich, bleibt die Zusage für Ost aus.')
      } else {
        lines.push('Alternative nur vor Beginn wählen. Dieselbe Antwortfrist gilt.')
        if (alt.kind==='phase') {
          if (alt.bands.length===2) lines.push('Liegt der Versatz unter '+alt.bands[1].firstAnswer+' µs?',
            'Ja → Impuls '+alt.bands[0].tick+'   Nein → Impuls '+alt.bands[1].tick)
          else lines.push('Versatz getrennt erfassen.',...bandText(alt.bands,'Versatz in µs'))
        } else lines.push('Selbst der genaue Versatz reicht nicht. Takt und Versatz vorab gemeinsam bestimmen.',
          'Aus den Nummern '+alt.ticks.join(', ')+' die erste wählen, deren Sollzeit mindestens '+
          alt.thresholdUs+' µs beträgt. Keine spätere Messung abwarten.')
      }
    }
  }
  lines.push('Bei unklaren Daten keine Zusage. Freigabe am Ziel erneut prüfen.')
  return lines.join('\n')
}

module.exports={createShift,answer,card}
if (require.main===module) {
  const [mode,...args] = process.argv.slice(2)
  try {
    const inspect = createShift()
    const sample = (lowUs,highUs,widthUs,readyUs)=>inspect({synthetic:true,lowUs,highUs,widthUs,readyUs})
    if (mode==='--stdin' && !args.length) {
      const value=JSON.parse(readFileSync(0,'utf8'))
      if (Array.isArray(value) && (!value.length || value.length>8000)) throw RangeError('Check batch size')
      console.log(JSON.stringify(Array.isArray(value)?value.map(inspect):inspect(value)))
    } else if (mode==='--karte' && [4,6].includes(args.length)) {
      const numeric = a=>/^(0|[1-9]\d*)$/.test(a)
      const group = args[4]?.split('-') ?? []
      if (group.length>2 || ![...args.slice(0,4),...group,...args.slice(5)].every(numeric))
        throw RangeError('Check answer')
      const [from,to] = group.map(Number)
      console.log(card(sample(...args.slice(0,4).map(Number)),group.length?[from,Number(args[5]),to]:null))
    } else if (mode==='--bericht' && !args.length) {
      const examples=[[56,57,5,51],[56,57,4,51],[57,58,1,51],[57,58,1,52]]
      console.log(examples.map(row=>card(sample(...row))).join('\n\n'))
    } else throw RangeError('Check arguments')
  } catch {
    console.error('Keine Zusage. Beispiel und Eingaben prüfen.')
    process.exitCode=2
  }
}
