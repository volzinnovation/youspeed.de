'use strict'
// Revisit a known holdout. Only the two final approaches have synthetic
// status messages. All other sections retain the strict snapshot model.
const {sample,snapshot} = require('./check-holdouts')
const {timedNetwork} = require('./journey')
const makeGraph = require('./graph')
const ways = {A:145404230,B:439494237}
const goal = 562
const clock = Object.freeze({day:0,start:79197,wet:false,flip:null})
const tick = n=>Number.isSafeInteger(n) && n>=0 && n<=180000000
function scaled(n,k) {
  const x = Math.round(n*k)
  if (Math.abs(n*k-x)>1e-5 || !Number.isSafeInteger(x)) throw Error('Off the fixture grid')
  return x
}

// A null end withdraws support. Issue times are per-way version numbers
// on a common elapsed clock. A later receipt never extends coverage.
function messages(throughUs,receivedUs=1792800) {
  if (!tick(receivedUs) || receivedUs<1600000 || receivedUs>=5548800)
    throw RangeError('Ungültiger Empfangszeitpunkt')
  if (!tick(throughUs) || throughUs<3000000) throw RangeError('Ungültiges Zeitfenster')
  const note = (way,issuedUs,receivedUs,throughUs)=>({way,issuedUs,receivedUs,throughUs})
  return [
    note(ways.A,0,0,120000000), note(ways.B,0,0,120000000),
    note(ways.A,1600000,receivedUs,null), note(ways.A,0,1792800,120000000),
    note(ways.A,3000000,3412800,throughUs), note(ways.B,3200000,3412800,null)
  ]
}

function validate(events) {
  if (!Array.isArray(events) || events.length>64) throw RangeError('Ungültiger Verlauf')
  for (const e of events) {
    if (!e || Object.keys(e).length!==4 ||
        !['way','issuedUs','receivedUs','throughUs'].every(k=>Object.hasOwn(e,k)) ||
        !Object.values(ways).includes(e.way) ||
        !tick(e.issuedUs) || !tick(e.receivedUs) || e.receivedUs<e.issuedUs ||
        e.throughUs!==null && (!tick(e.throughUs) || e.throughUs<e.issuedUs))
      throw RangeError('Ungültige Meldung')
  }
}

function evidence(events,way,atUs) {
  const seen = events.filter(e=>e.way===way && e.receivedUs<=atUs)
  if (!seen.length) return {reason:'missing'}
  const issuedUs = Math.max(...seen.map(e=>e.issuedUs))
  const ends = new Set(seen.filter(e=>e.issuedUs===issuedUs).map(e=>e.throughUs))
  if (ends.size!==1) return {issuedUs,reason:'conflict'}
  const [throughUs] = ends
  if (throughUs===null) return {issuedUs,reason:'withdrawn'}
  if (throughUs<atUs) return {issuedUs,throughUs,reason:'expired'}
  return {issuedUs,throughUs}
}

// The two ways are the only incoming arcs, occur once each, and end
// at the destination. For a fixed last arc the earliest arrival decides
// whether any path can finish inside the interval.
function build(data,ids) {
  const entrances = []
  for (const [a,b,way,,,forward,backward] of data.edges) {
    const incoming = ids[b]===goal && forward>=0 || ids[a]===goal && backward>=0
    if (incoming) entrances.push(way)
    if (Object.values(ways).includes(way) && !incoming) throw Error('Nonterminal way')
  }
  if (entrances.length!==2 || !Object.values(ways).every(w=>entrances.includes(w)))
    throw Error('Unexpected approaches')
  const network = timedNetwork(data,makeGraph)
  return function compare(node,atUs,events) {
    const alternatives = Object.entries(ways).map(([name,way])=>{
      const basis = evidence(events,way,atUs)
      const row = {name,way,...basis}
      if (row.reason) return row
      const closedWays = new Set(Object.values(ways).filter(w=>w!==way))
      const path = network.leg(ids.indexOf(node),ids.indexOf(goal),{...clock,closedWays},atUs/1e6)
      if (!path) return {...row,reason:'outside'}
      const finishUs = atUs+scaled(path.seconds,1e6)
      if (finishUs>basis.throughUs) return {...row,reason:'short',shortByUs:finishUs-basis.throughUs}
      const {arc,exit} = path.steps[0]
      const first = {to:ids[arc.to],exitUs:scaled(exit,1e6),distanceDm:scaled(arc.meters,10)}
      return {...row,finishUs,distanceDm:scaled(path.meters,10),first,sections:path.steps.map(s=>s.arc.edge)}
    })
    const ranked = alternatives.filter(x=>!x.reason).sort((a,b)=>a.finishUs-b.finishUs)
    return {selected:ranked[0]?.name??null,alternatives}
  }
}

// Once a section has begun there is no new turn until the next node.
// Remove an unsupported ETA immediately. A later receipt can only enter
// another comparison at the next node. At the node itself compare once.
function interruption(events,option,atUs) {
  const times = events.filter(e=>e.way===option.way &&
    e.receivedUs>atUs && e.receivedUs<option.first.exitUs).map(e=>e.receivedUs)
  for (const receivedUs of times.sort((a,b)=>a-b)) {
    const basis = evidence(events,option.way,receivedUs)
    if (basis.reason || basis.throughUs<option.finishUs)
      return {atUs:receivedUs,reason:basis.reason||'short',next:option.first.to}
  }
  return null
}

function exercise() {
  const data = snapshot('freiburg')
  const window = sample(data).find(s=>s.i===759)
  const small = build(window.data,window.ids)
  const wide = build(data,data.nodes.map((_,i)=>i))

  // Only the larger model advances the simulated trip. Never go back
  // to the departure node to evaluate the next message.
  return function replay(history) {
    validate(history)
    const events = history.map(e=>({...e}))
    let node = 675, atUs = 0, distanceDm = 0, previous = null
    const frames = [], traveled = []
    while (node!==goal) {
      const local = small(node,atUs,events), region = wide(node,atUs,events)
      const current = region.selected
      const change = !current ? (previous?'withdraw':'none') :
        frames.at(-1)?.interruption ? 'recompute' :
        !previous ? 'start' : previous===current ? 'keep' : 'replace'
      frames.push({node,atUs,distanceDm,traveled:[...traveled],previous,change,local,region})
      if (!current || node===398) break // Last comparison, no simulated return drive.
      const option = region.alternatives.find(a=>a.name===current)
      const {to,exitUs,distanceDm:distance} = option.first
      if (![397,398,goal].includes(to) || traveled.length>=2)
        throw Error('Unexpected prefix on the frozen trip')
      frames.at(-1).interruption = interruption(events,option,atUs)
      traveled.push(option.sections[0])
      atUs = exitUs
      distanceDm += distance
      node = to
      previous = current
    }
    const last = frames.at(-1)
    const selected = last.interruption ? null : last.region.selected
    const finishUs = last.region.alternatives.find(a=>a.name===selected)?.finishUs??null
    const decision = {atUs:last.interruption?.atUs??last.atUs,selected,finishUs}
    return {synthetic:true,source:data.source,seed:window.i,goal,clock,events,frames,decision}
  }
}

const action = {start:'Start',keep:'Beibehalten',replace:'Vorschlag geändert',
  recompute:'Am nächsten Knoten neu berechnet',
  withdraw:'Vorschlag und Zielzeit entfallen',none:'Keine Empfehlung'}
const refusal = {outside:'kein Weg im Ausschnitt',withdrawn:'Bestätigung zurückgezogen',
  short:'Bestätigung zu kurz',expired:'Bestätigung abgelaufen',missing:'Bestätigung fehlt',conflict:'widersprüchliche Meldungen'}
const seconds = us=>(us/1e6).toFixed(6).replace('.',',')+' s'
const meters = dm=>(dm/10).toFixed(1).replace('.',',')+' m'
function report(result) {
  const lines = [
    'Freiburg · Zwei Zugänge zur Kronenstraße',
    'Synthetische Fahrt auf dem Kartenstand '+result.source.snapshot+'. Keine Navigation.',
    'Das Modell kennt weder Verkehr noch Abbiegeverbote.',
    'A und B tragen denselben Straßennamen. Jede Bestätigung gilt nur für einen Zugang.',
    'Zeiten ab Start. Die Bestätigung muss bis zur Ankunft reichen.'
  ]
  for (const f of result.frames) {
    lines.push('',seconds(f.atUs)+' · '+meters(f.distanceDm)+' zurückgelegt · Knoten '+f.node,
      '  '+action[f.change]+(f.region.selected?' · '+f.region.selected:''))
    for (const a of f.region.alternatives) {
      const detail = a.reason==='short' ? 'Bestätigung endet '+seconds(a.shortByUs)+' vor der Ankunft' :
        a.reason ? refusal[a.reason] :
          meters(a.distanceDm)+' verbleiben über '+a.sections.length+
            (a.sections.length===1?' Abschnitt':' Abschnitte')+', Ziel bei '+seconds(a.finishUs)
      lines.push('  '+a.name+' · '+detail+(a.throughUs!==undefined?' · gültig bis '+seconds(a.throughUs):''))
      if (result.events.some(e=>e.way===a.way && e.receivedUs===f.atUs && e.issuedUs<a.issuedUs))
        lines.push('  Eine ältere Meldung zu '+a.name+' trifft erneut ein. Sie ändert den Stand nicht.')
    }
    if (f.interruption) lines.push('  '+seconds(f.interruption.atUs)+
      ' · '+refusal[f.interruption.reason]+'. Vorschlag und Zielzeit entfallen unterwegs.',
      f.interruption.next===result.goal?'  Die letzte Abzweigung liegt bereits zurück.':
        '  Neuer Vergleich frühestens am Knoten '+f.interruption.next+'.')
    if (f.local.alternatives[0].reason==='outside')
      lines.push('  Der kleine Ausschnitt enthält keinen Rückweg zu A. Die größere Karte enthält eine Schleife.')
    if (!f.region.selected) lines.push('  Ein fehlender Nachweis belegt keine Straßensperrung.')
  }
  const {selected,finishUs} = result.decision
  lines.push('',selected?'Letzter Stand · '+selected+' · Ziel bei '+seconds(finishUs):
    'Letzter Stand · kein Vorschlag, keine Zielzeit')
  return lines.concat('',result.source.attribution).join('\n')
}

if (require.main===module) {
  const [mode='--bericht',raw='102639599',received='1792800',...rest] = process.argv.slice(2)
  if (!['--bericht','--json'].includes(mode) || rest.length || ![raw,received].every(x=>/^[1-9]\d{0,8}$/.test(x)))
    throw RangeError('Erwartet --bericht oder --json und optional Gültigkeitsende und Empfang in Mikrosekunden')
  const result = exercise()(messages(Number(raw),Number(received)))
  console.log(mode==='--bericht' ? report(result) : JSON.stringify(result,null,2))
}

module.exports={exercise,messages,report,build,evidence,ways:Object.freeze(ways)}
