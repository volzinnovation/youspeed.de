'use strict'
// The supervisor retains a private observation away from the simulated desk.
// Neither taking nor comparing an observation submits a ticket.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {createHash} = require('node:crypto')
const {DatabaseSync} = require('node:sqlite')
const {time,attribution} = require('./freiburg-restart')
const {preparePair,deliveryDesk,stopSnapshot} = require('./freiburg-cutoff')
const check = ok=>{if (!ok) throw RangeError('Beide Stoppmeldungen mit der Aufsicht prüfen')}
const digest = value=>createHash('sha256').update(JSON.stringify(value)).digest('hex')

// A restored directory may move. Bind the permit, ordered roster and exact
// competing ticket instead. The checksum only detects accidental changes.
const scope = ({job,tickets},id)=>digest([job.slice(1),tickets,id])

function encode(pair,id,first,recorded) {
  const fields = ['stop/1',scope(pair,id),first,recorded]
  return JSON.stringify([...fields,digest(fields)])
}

function checkpoint(pair,id) {
  try {
    const {owner,prefix,recorded} = stopSnapshot(pair)
    check(owner && owner!==id && pair.tickets.includes(id))
    return encode(pair,id,digest(prefix),recorded)
  } catch {return null}
}

function compare(pair,id,saved) {
  try {
    check(typeof id==='string' && pair.tickets.includes(id))
    check(typeof saved==='string' && saved.length<=256)
    const [,,first,recorded] = JSON.parse(saved)
    check(typeof first==='string' && /^[a-f0-9]{64}$/.test(first) && typeof recorded==='boolean')
    check(saved===encode(pair,id,first,recorded))
    const current = stopSnapshot(pair)
    if (digest(current.prefix)!==first || (recorded && !current.recorded)) return 'disputed'
    if (!current.recorded) return 'unconfirmed'
    return recorded?'confirmed':'advanced'
  } catch {return 'unknown'}
}

// Copy only closed synthetic books. The supervisor's observations never
// enter these directories, so they survive loss of the local records.
function copy(pair,folder) {
  fs.cpSync(pair.job[0],folder,{recursive:true})
  return {job:[folder,...pair.job.slice(1)],tickets:pair.tickets}
}

function trial(deadlineUs,withdrawUs,reserveUs,start,order,root=os.tmpdir()) {
  check(time(start) && typeof order==='string' && [...order].sort().join('')==='ACXY')
  const folder = fs.mkdtempSync(path.join(root,'atlas-witness-'))
  try {
    const terms = {deadlineUs,withdrawUs,reserveUs}
    const pair = preparePair(fs.mkdtempSync(path.join(folder,'desk-')),terms)
    const [X,Y] = pair.tickets
    const papers = {X,Y}
    const [winner,other] = order.match(/[XY]/g).map(key=>papers[key])
    let empty, first, early, late, before
    for (const task of order) {
      const desk = deliveryDesk(pair)
      if (task==='A') desk.register()
      else if (task==='C') desk.claim(()=>start)
      else if (papers[task]===winner) {
        empty = copy(pair,path.join(folder,'empty'))
        desk.submit(winner)
        early = checkpoint(pair,other)
        before = compare(pair,other,early)
      } else {
        first = copy(pair,path.join(folder,'first'))
        desk.submit(other)
        late = checkpoint(pair,other)
      }
    }
    const {decision} = stopSnapshot(pair)
    const local = copy(pair,path.join(folder,'local'))
    const gate = path.join(local.job[0],'gate.db')
    const db = new DatabaseSync(gate)
    try {db.exec("UPDATE second_stop SET other=other || ' '")}
    finally {db.close()}
    const damaged = compare(local,other,late)
    fs.copyFileSync(path.join(pair.job[0],'gate.db'),gate)
    return {...terms,start,order,decision,before,after:compare(pair,other,late),
      rolledBack:compare(first,other,late),damaged,wrong:compare(pair,winner,late),
      restored:compare(local,other,late),stale:compare(pair,other,early),
      erased:compare(empty,other,late),missing:compare(pair,other,null)}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function exercise(root=os.tmpdir()) {
  const rows = ['ACXY','AXCY','YXCA'].map(o=>trial(8000000,null,null,4244000,o,root))
  return {synthetic:true,rows,attribution}
}

function report({rows,attribution}) {
  const label = {confirmed:'belegt',unconfirmed:'offen',advanced:'neuer Eingang',
    disputed:'Widerspruch',unknown:'unklar',cancelled:'gestoppt','too-late':'zu spät'}
  return ['Freiburg · Was erkennt die Aufsicht nach einer Wiederherstellung?',
    'A erfasst. C prüft für Nord. X und Y melden jeweils einen Stopp.',
    ...rows.map(r=>[r.order,'erster Stopp '+label[r.decision],
      'zweiter Eingang '+label[r.before]+' → '+label[r.after],
      'ältere Kopie am Schalter '+label[r.rolledBack],'Schaden '+label[r.damaged],
      'wiederhergestellt '+label[r.restored]].join(' · ')),
    'Bei Widerspruch oder fehlendem Nachweis getrennt prüfen. Keine automatische Wiederholung.',
    'Nur Modellentscheidungen. Keine Fahrtbestätigung, Navigation oder Abrechnung.',attribution].join('\n')
}

module.exports={checkpoint,compare,trial,exercise,report}
if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  check(!rest.length && ['--bericht','--json'].includes(mode))
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}
