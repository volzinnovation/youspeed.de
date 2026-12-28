'use strict'
// A local checkpoint for one synthetic trip. The revision floor survives
// reopening. Both the current head and the actual reply are still needed.
const {readFileSync} = require('node:fs')
const {fixture,inspectFork} = require('./freiburg-buffer')
const first = 3412800, decision = 4244000, limit = 8000000
const prior = {atUs:first,A:first,B:first}
const keys = (x,list)=>x && typeof x==='object' && !Array.isArray(x) &&
  Reflect.ownKeys(x).length===list.length && list.every(k=>Object.hasOwn(x,k))
const time = (n,end)=>Number.isSafeInteger(n) && n>=0 && n<=end
function checkHead(x) {
  if (!keys(x,['atUs','A','B']) || !time(x.atUs,17928000) || x.atUs<1792800 ||
      !time(x.A,x.atUs) || !time(x.B,x.atUs)) throw RangeError('Ungültiger Prüfstand')
}

// The file stores only the fixed assignment and observed revision numbers.
// It never stores a suggestion, receipt body, fee, ETA or current permission.
function save(head=prior,deadlineUs=limit) {
  checkHead(head)
  if (!time(deadlineUs,180000000)) throw RangeError('Ungültige Zielvorgabe')
  const {atUs,A,B} = head
  return JSON.stringify({synthetic:true,job:'freiburg-397-562-v1',deadlineUs,
    checkpoint:{atUs,A,B},action:'Neu prüfen'})+'\n'
}

function restore(text,releaseUs,deadlineUs) {
  const fail = ()=>{ throw RangeError('Kein passendes Einsatzblatt') }
  if (typeof text!=='string' || text.length>256) fail()
  let sheet
  try { sheet = JSON.parse(text) } catch { fail() }
  const head = sheet?.checkpoint
  if (!head || text!==save(head,deadlineUs) || head.atUs>releaseUs) fail()
  return head
}

function reason(option,head,now,atUs) {
  if (now===null) return 'offline'
  const {entrance,issuedUs} = option
  const required = now[entrance]
  if (now.atUs!==atUs || required<head[entrance] || issuedUs>required) return 'stale'
  if (issuedUs===null || issuedUs<required) return 'missing'
  return option.reason
}

function create() {
  const inspect = inspectFork()
  return (input,sheet=save(prior,input?.deadlineUs))=>{
    if (!keys(input,['synthetic','events','releaseUs','deadlineUs','witness']))
      throw RangeError('Ungültige Anfrage')
    const {witness,...query} = input
    if (witness!==null) checkHead(witness)
    const {options,attribution} = inspect(query)
    const atUs = query.releaseUs
    const head = restore(sheet,atUs,query.deadlineUs)
    const checks = {}
    let best = null
    for (const row of options) {
      const status = reason(row,head,witness,atUs)
      checks[row.entrance] = status
      if (status==='ready' && (!best || row.finishUs<best.finishUs)) best = row
    }
    const status = best?'ready':Object.values(checks).includes('deadline')?'deadline':'unsupported'
    return {synthetic:true,atUs,selected:best?.entrance??null,finishUs:best?.finishUs??null,
      reason:status,checks,attribution}
  }
}

function example(mode='neu') {
  const x = fixture(0,decision,limit)
  x.witness = {atUs:decision,A:4000000,B:first}
  const previous = x.events.at(-1)
  // Two older replies arrive together. One was issued before the loss.
  x.events.push({...previous,issuedUs:3900000,receivedUs:4200000,state:'withheld',throughUs:null},
    {...previous,receivedUs:4200000})
  const correction = {...previous,issuedUs:4000000,receivedUs:4100000}
  switch (mode) {
    case 'neu': break
    case 'luecke':
      x.releaseUs = 3900000
      x.witness = {atUs:x.releaseUs,A:x.releaseUs,B:first}
      return x
    case 'wechsel':
      x.deadlineUs = 9000000
      x.witness = {atUs:decision,A:3900000,B:4200000}
      x.events.push({...previous,entrance:'B',issuedUs:4200000,receivedUs:4200000,throughUs:8864000})
      return x
    case 'offline': x.witness = null; return x
    case 'widerruf': x.witness.A = 3900000; return x
    case 'alt': x.events = x.events.slice(0,5); return x
    case 'genau': correction.receivedUs = decision; break
    case 'spaet': correction.receivedUs = decision+1; break
    case 'kurz': correction.throughUs = limit-1; break
    case 'streit': x.events.push({...correction,state:'withheld',throughUs:null}); break
    default: throw RangeError('Unbekanntes Beispiel')
  }
  x.events.push(correction)
  return x
}

const explanations = {
  offline:'aktueller Prüfstand fehlt',stale:'Prüfstand veraltet oder nicht passend',
  missing:'aktuelle Antwort fehlt',conflict:'widersprüchliche Antworten',withheld:'Auskunft zurückgezogen',
  expired:'Gültigkeit abgelaufen',short:'Gültigkeit reicht nicht bis zum Ziel',
  deadline:'Zielzeit verfehlt',ready:'für diese Rechnung belegt'
}
const seconds = t=>(t/1e6).toFixed(6).replace('.',',')+' s'
function report(result) {
  const lines = ['Freiburg · Einsatzblatt für zwei Zugänge',
    'Synthetisches Beispiel, keine Navigation. Am ersten Abzweig wurde noch nicht entschieden.',
    'Neu geprüft bei '+seconds(result.atUs)+' ab Start. Die Kopie allein gibt keinen Weg frei.']
  for (const [name,status] of Object.entries(result.checks))
    lines.push('Zugang '+name+' · '+explanations[status])
  lines.push('',result.selected?'Modellvorschlag '+result.selected+' · Ziel bei '+seconds(result.finishUs)+
    '. Bei neuen Meldungen erneut prüfen.':'Kein Vorschlag, keine Zielzeit. Neue Prüfung vor der Wahl erforderlich.',
    'Fehlende Angaben belegen keine Straßensperrung. Gebühren sind getrennt zu prüfen.',result.attribution)
  return lines.join('\n')
}

if (require.main===module) {
  try {
    const [mode='--bericht',name,...rest] = process.argv.slice(2)
    if (rest.length || mode==='--save' && ![undefined,'8','9'].includes(name) ||
        !['--save','--open','--bericht','--json'].includes(mode)) throw RangeError()
    if (mode==='--save') process.stdout.write(save(prior,Number(name??8)*1e6))
    else {
      const scenario = mode==='--open' && name===undefined?'offline':name
      const result = create()(example(scenario),mode==='--open'?readFileSync(0,'utf8'):undefined)
      console.log(mode==='--json'?JSON.stringify(result):report(result))
    }
  } catch {
    console.error('Einsatzblatt nicht verwendbar. Bitte Eingabe und Prüfstand prüfen.')
    process.exitCode = 1
  }
}

module.exports={create,save,example,report}
