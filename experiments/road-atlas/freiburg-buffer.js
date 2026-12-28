'use strict'
// Synthetic departure comparison. Neither the holder nor the route solver
// has access to a supplier, account ledger or a real place to wait.
const {readFileSync} = require('node:fs')
const {snapshot} = require('./check-holdouts')
const {build,evidence,ways} = require('./freiburg-return')
const fork = 1792800, latest = 17928000, limit = 180000000
const tick = n=>Number.isSafeInteger(n) && n>=0 && n<=limit
const shape = (x,keys)=>x && typeof x==='object' && !Array.isArray(x) &&
  Object.keys(x).length===keys.length && keys.every(k=>Object.hasOwn(x,k))

function fixture(delayUs=0,releaseUs=3412800,deadlineUs=8000000) {
  if (!tick(delayUs) || delayUs>1000000) throw RangeError('Ungültige Verzögerung')
  const note = (entrance,issuedUs,throughUs,receivedUs=issuedUs)=>
    ({entrance,issuedUs,receivedUs,state:throughUs===null?'withheld':'open',throughUs})
  return {synthetic:true,releaseUs,deadlineUs,events:[
    note('A',0,5548800),note('B',0,6412800),note('A',fork,null),
    note('B',3412800,null),note('A',3412800,102639600,3412800+delayUs)
  ]}
}

function lapse(releaseUs=3412800) {
  const x = fixture(0,releaseUs)
  const prior = x.events.at(-1)
  x.events.push(
    {entrance:'A',issuedUs:4000000,receivedUs:4000000,state:'withheld',throughUs:null},
    {...prior,issuedUs:4100000,receivedUs:4100000})
  return x
}

function read(input) {
  if (!shape(input,['synthetic','events','releaseUs','deadlineUs']) || input.synthetic!==true ||
      !tick(input.releaseUs) || input.releaseUs<fork || input.releaseUs>latest ||
      !tick(input.deadlineUs) || !Array.isArray(input.events) || input.events.length>32)
    throw RangeError('Ungültiger Vergleich')
  return Array.from(input.events,e=>{
    if (!shape(e,['issuedUs','receivedUs','throughUs','entrance','state']) ||
        typeof e.entrance!=='string' || !Object.hasOwn(ways,e.entrance) ||
        !tick(e.issuedUs) || !tick(e.receivedUs) || e.receivedUs<e.issuedUs ||
        !(e.state==='open' && tick(e.throughUs) && e.throughUs>=e.issuedUs ||
          e.state==='withheld' && e.throughUs===null))
      throw RangeError('Ungültige Eingangsmeldung')
    return {way:ways[e.entrance],issuedUs:e.issuedUs,receivedUs:e.receivedUs,throughUs:e.throughUs}
  }).sort((a,b)=>a.receivedUs-b.receivedUs)
}

// These specific strict paths attain the time-independent lower bounds
// in check-freiburg-return.js. They contain no conditional sections.
// Compute their lengths from the larger frozen extract before any query.
function network() {
  const de = snapshot('freiburg')
  const solve = build(de,de.nodes.map((_,i)=>i))
  const both = Object.values(ways).map(way=>({way,issuedUs:0,receivedUs:0,throughUs:limit}))
  function routes(node) {
    return Object.fromEntries(solve(node,0,both).alternatives.map(row=>{
      if (row.reason || row.sections.some(i=>Object.keys(de.edges[i][7]).length))
        throw Error('Expected constant-speed paths')
      return [row.name,row]
    }))
  }
  const start = routes(397), later = routes(398)
  if (start.A.first.to!==562 || start.B.first.to!==398 || later.B.first.to!==562 ||
      start.B.first.exitUs+later.B.finishUs!==start.B.finishUs) throw Error('Unexpected split')
  return {start,later,cross:start.B.first.exitUs,attribution:de.source.attribution}
}

function support(events,name,atUs,finishUs) {
  const basis = evidence(events,ways[name],atUs)
  if (basis.reason) return basis.reason==='withdrawn'?'withheld':basis.reason
  return finishUs>basis.throughUs?'short':'ready'
}

function evaluate(routes,node,atUs,events,deadlineUs) {
  const alternatives = Object.entries(routes).map(([entrance,path])=>{
    const finishUs = atUs+path.finishUs
    let reason = support(events,entrance,atUs,finishUs)
    if (reason==='ready' && finishUs>deadlineUs) reason='deadline'
    return {entrance,reason,finishUs:reason==='ready'?finishUs:null}
  })
  const best = alternatives.filter(x=>x.reason==='ready').sort((a,b)=>a.finishUs-b.finishUs)[0]
  const reason = best?'ready':alternatives.some(x=>x.reason==='deadline')?'deadline':'unsupported'
  return {node,atUs,selected:best?.entrance??null,finishUs:best?.finishUs??null,reason,alternatives}
}

// Loss cancels the displayed estimate during a committed leg. Reconsider
// only at the next modeled decision point. A report at that point joins
// its comparison. A loss at the final arrival still cancels the estimate.
function follow(frame,events,nextUs=null) {
  for (const e of events) {
    if (e.receivedUs<=frame.atUs || e.way!==ways[frame.selected]) continue
    if (nextUs===null ? e.receivedUs>frame.finishUs : e.receivedUs>=nextUs) break
    const reason = support(events,frame.selected,e.receivedUs,frame.finishUs)
    if (reason!=='ready') return {atUs:e.receivedUs,reason}
  }
  return null
}

function plan(map,events,releaseUs,deadlineUs) {
  const first = evaluate(map.start,397,releaseUs,events,deadlineUs)
  const frames = [first]
  if (first.selected==='B') {
    const nextUs = releaseUs+map.cross
    first.interruption = follow(first,events,nextUs)
    frames.push(evaluate(map.later,398,nextUs,events,deadlineUs))
  }
  const last = frames.at(-1)
  const {atUs,selected,finishUs,reason} = last
  if (selected) last.interruption = follow(last,events)
  const decision = last.interruption ?
    {atUs:last.interruption.atUs,selected:null,finishUs:null,reason:'interrupted'} :
    {atUs,selected,finishUs,reason}
  return {frames,decision}
}

// Retrospective only. Each node time and possible finish is t + a fixed
// offset. Decisions can change only across a receipt, coverage horizon
// or deadline shifted by one of those offsets. Include both sides of
// equality on the integer grid. Group only uninterrupted, on-time trips.
function windows(map,events,deadlineUs) {
  const offsets = [0,map.cross,map.start.A.finishUs,map.start.B.finishUs,map.cross+map.later.A.finishUs]
  const cuts = new Set([fork,latest+1])
  for (const time of [deadlineUs,...events.flatMap(e=>[e.receivedUs,e.throughUs])]) {
    if (time===null) continue
    for (const offset of offsets) for (const t of [time-offset,time-offset+1])
      if (fork<t && t<=latest) cuts.add(t)
  }
  const sorted = [...cuts].sort((a,b)=>a-b), groups = []
  for (const [i,firstUs] of sorted.slice(0,-1).entries()) {
    const lastUs = sorted[i+1]-1
    const {frames,decision} = plan(map,events,firstUs,deadlineUs)
    if (!decision.selected || frames.some(f=>f.interruption)) continue
    const depart = frames[0].selected, finish = decision.selected, last = groups.at(-1)
    if (last && last.lastUs+1===firstUs && last.depart===depart && last.finish===finish)
      last.lastUs = lastUs
    else groups.push({firstUs,lastUs,depart,finish})
  }
  return groups
}

// Inspection at the first fork only. No leg, future loss or retrospective
// window is available to the dispatcher checking a saved sheet.
function inspectFork() {
  const map = network()
  return input=>{
    const {releaseUs,deadlineUs} = input
    const events = read(input).filter(e=>e.receivedUs<=releaseUs)
    const frame = evaluate(map.start,397,releaseUs,events,deadlineUs)
    const options = frame.alternatives.map(row=>({...row,
      issuedUs:evidence(events,ways[row.entrance],releaseUs).issuedUs??null}))
    return {options,attribution:map.attribution}
  }
}

function create() {
  const map = network()
  return input=>{
    const events = read(input)
    const {releaseUs,deadlineUs} = input
    return {synthetic:true,releaseUs,deadlineUs,attribution:map.attribution,
      immediate:plan(map,events,fork,deadlineUs),buffered:plan(map,events,releaseUs,deadlineUs),
      surviving:windows(map,events,deadlineUs)}
  }
}

const seconds = us=>(us/1e6).toFixed(6).replace('.',',')+' s'
const labels = {ready:'im Zeitfenster',deadline:'Zielzeit verfehlt',withheld:'Auskunft zurückgezogen',
  missing:'Antwort fehlt',short:'Gültigkeit zu kurz',expired:'abgelaufen',conflict:'widersprüchliche Angaben'}
function report(result) {
  const lines = ['Freiburg · Zwei Zugänge im Modell',
    'Synthetische Fahrt, keine Navigation. Zeiten ab Start. Ziel bis '+seconds(result.deadlineUs)+'.',
    'Wer am ersten Abzweig B wählt, erreicht nach 1,62 s den zweiten.',
    'Von dort führt der Weg zu A über eine Schleife von weiteren 1.379,3 m.']
  for (const [label,trip] of [['Sofort',result.immediate],['Später',result.buffered]]) {
    const t = trip.frames[0].atUs
    lines.push('',label+' · Entscheidung bei '+seconds(t)+' · Wartezeit '+seconds(t-fork))
    for (const f of trip.frames) {
      lines.push('  Knoten '+f.node+' · '+f.alternatives.map(a=>a.entrance+' '+labels[a.reason]).join(' · '))
      if (f.interruption) lines.push('  Zeitangabe entfällt bei '+seconds(f.interruption.atUs)+
        ' · '+labels[f.interruption.reason]+'. Eine spätere Antwort ersetzt keine neue Entscheidung.')
    }
    const d = trip.decision
    lines.push(d.selected?'  Zugang '+d.selected+' · Ziel bei '+seconds(d.finishUs):'  Kein Vorschlag, keine Zielzeit.')
  }
  lines.push('','Rückblick · Zeitpunkt der Wahl am ersten Abzweig ohne spätere Unterbrechung')
  for (const w of result.surviving)
    lines.push('  '+(w.firstUs===w.lastUs?'nur '+seconds(w.firstUs):seconds(w.firstUs)+' bis '+seconds(w.lastUs))+
      ' · '+w.depart+' → '+w.finish)
  if (!result.surviving.length) lines.push('  Kein passender Zeitpunkt.')
  return lines.concat('Eine fehlende Auskunft belegt keine Sperrung. Kein realer Warteplatz geprüft.',result.attribution).join('\n')
}

if (require.main===module) {
  const [mode='--bericht',...args] = process.argv.slice(2)
  if (!['--stdin','--json','--bericht','--luecke'].includes(mode) ||
      args.length>(mode==='--stdin'?0:mode==='--luecke'?1:3) ||
      args.some(x=>!/^(0|[1-9]\d{0,8})$/.test(x))) throw RangeError('Ungültige Optionen')
  const input = mode==='--stdin'?JSON.parse(readFileSync(0,'utf8')):
    mode==='--luecke'?lapse(...args.map(Number)):fixture(...args.map(Number))
  const result = create()(input)
  console.log(['--bericht','--luecke'].includes(mode)?report(result):JSON.stringify(result))
}

module.exports={create,fixture,lapse,report,inspectFork}
