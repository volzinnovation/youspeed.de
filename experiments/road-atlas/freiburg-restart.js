'use strict'
// One synthetic job, with a restorable desk file and one trusted SQLite
// register. The register, fixed event schedule and clock must stay current.
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const {randomUUID} = require('node:crypto')
const {DatabaseSync} = require('node:sqlite')
const {create,snapshot} = require('./freiburg-shift')
// A read-only recovery does not need the route solver.
let make
const teams = ['north','south']
const firstUs = 3412800, cut = 4244000
const hidden = reason=>({reason,selected:null,finishUs:null})
const attribution = require('./check-holdouts').snapshot('freiburg').source.attribution
const check = ok=>{if (!ok) throw RangeError('Prüfstand oder Eingabe unbrauchbar')}
const time = t=>Number.isSafeInteger(t) && t>=firstUs && t<=17928000

function observe(t,{deadlineUs,withdrawUs,reserveUs}) {
  check(time(t))
  const x = snapshot(t,false,deadlineUs)
  // The trusted revision changes immediately. Its negative notice is
  // delayed, while the independent B alternative may already be available.
  if (withdrawUs!==null && t>=withdrawUs) {
    x.witness.A = withdrawUs
    if (t>=withdrawUs+300000) x.events.push({entrance:'A',state:'withheld',
      issuedUs:withdrawUs,receivedUs:withdrawUs+300000,throughUs:null})
  }
  if (reserveUs!==null && t>=reserveUs) {
    x.witness.B = reserveUs
    x.events.push({entrance:'B',state:'open',issuedUs:reserveUs,receivedUs:reserveUs,throughUs:9000000})
  }
  return x
}

function sheet(job,rows) {
  // Neither a receipt nor permission. A prefix can be reconciled, but
  // the local copy must never populate the independent register.
  return JSON.stringify({synthetic:true,job:job.id,deadlineUs:job.deadlineUs,driver:2,
    tried:rows.map(r=>r.team)})
}

function schedule(deadlineUs,withdrawUs,reserveUs) {
  check(Number.isSafeInteger(deadlineUs) && deadlineUs>=0 && deadlineUs<=180000000)
  check(withdrawUs===null || (time(withdrawUs) && withdrawUs>4000000))
  check(reserveUs===null || (time(reserveUs) && reserveUs>firstUs && reserveUs<=9000000))
}

// The desk sheet omits both event times. Check all three fields against
// the approved terms inside the same transaction as the read or claim.
function checkSchedule(job,terms) {
  check(job.deadlineUs===terms.deadlineUs && job.withdrawUs===terms.withdrawUs &&
    job.reserveUs===terms.reserveUs)
}

function setup(folder,deadlineUs=8000000,withdrawUs=null,reserveUs=null) {
  schedule(deadlineUs,withdrawUs,reserveUs)
  const file = path.join(folder,'authority.db')
  fs.closeSync(fs.openSync(file,'wx',0o600))
  const db = new DatabaseSync(file)
  // An opaque job label, not a credential. Directory names can repeat.
  const id = randomUUID()
  try {
    db.exec(`PRAGMA synchronous=FULL;
      CREATE TABLE job (id TEXT PRIMARY KEY, deadlineUs INTEGER NOT NULL,
        withdrawUs INTEGER, reserveUs INTEGER) STRICT;
      CREATE TABLE log (n INTEGER PRIMARY KEY CHECK(n IN (1,2)),
        team TEXT UNIQUE NOT NULL CHECK(team IN ('north','south')),
        atUs INTEGER NOT NULL, reason TEXT NOT NULL) STRICT;
      CREATE UNIQUE INDEX one_release ON log(reason) WHERE reason='released';`)
    db.prepare('INSERT INTO job VALUES(?,?,?,?)').run(id,deadlineUs,withdrawUs,reserveUs)
  } finally {db.close()}
  return {file,initial:sheet({id,deadlineUs},[])}
}

// Both teams have one claim after the change from driver 1 to 2. Acquire
// the register first. A waiting worker cannot use the time it joined the queue.
function attempt(file,copy,team,clock,driver=null,terms=undefined) {
  check(teams.includes(team) && typeof clock==='function' && fs.lstatSync(file).isFile())
  if (driver!==null) check(!(fs.lstatSync(file).mode & 0o077))
  const db = new DatabaseSync(file)
  try {
    const book = driver===null?null:require('./freiburg-receipt').register(driver)
    db.exec('PRAGMA busy_timeout=5000')
    if (book) book.attach(db)
    db.exec('PRAGMA synchronous=FULL; BEGIN IMMEDIATE')
    // Enrolled jobs must use their separate driver record, even on retry.
    if (!book) check(db.prepare('PRAGMA main.user_version').get().user_version===0)
    const receipt = book?.verify(db,copy)
    const jobs = db.prepare('SELECT * FROM job').all()
    const rows = db.prepare('SELECT * FROM log ORDER BY n').all()
    check(jobs.length===1 && rows.every((r,i)=>r.n===i+1))
    const [job] = jobs
    if (terms!==undefined) checkSchedule(job,terms)
    const prefixes = rows.map(r=>sheet(job,rows.slice(0,r.n)))
    check(copy===sheet(job,[]) || prefixes.includes(copy))
    const send = result=>{
      db.exec('COMMIT')
      return {result,copy:sheet(job,rows),released:rows.filter(r=>r.reason==='released').length}
    }
    // A previous release retires every outstanding claim, even after
    // process loss. Do not fetch, recompute or return its old route.
    if (receipt?.view.state==='cancelled') return send(hidden('cancelled'))
    if (rows.some(r=>r.reason==='released')) return send(hidden('spent'))
    if (rows.some(r=>r.team===team)) return send(hidden('invalid'))
    make ??= create()
    const current = make(job.deadlineUs)
    current.assign(2)
    const claims = Object.fromEntries(teams.map(t=>[t,current.prepare(t)]))
    const submit = (t,at)=>current.depart(t,claims[t],observe(at,job))
    // Restore prior unsuccessful checks including revision and clock floors.
    for (const r of rows) check(submit(r.team,r.atUs).reason===r.reason)
    const atUs = clock()
    const result = submit(team,atUs)
    db.prepare('INSERT INTO log VALUES(?,?,?,?)').run(rows.length+1,team,atUs,result.reason)
    rows.push({team,atUs,reason:result.reason})
    if (book) book.advance(db,copy)
    return send(result)
  } finally {
    // SQLite rolls an uncommitted transaction back on close.
    db.close()
  }
}

function settings(options) {
  check(options && typeof options==='object' && !Array.isArray(options))
  const {first='north',atUs=cut,secondUs=cut+1,deadlineUs=8000000,
    withdrawUs=null,reserveUs=null,lost=true,rollback=true} = options
  check(Object.keys(options).every(k=>['first','atUs','secondUs','deadlineUs',
    'withdrawUs','reserveUs','lost','rollback'].includes(k)))
  check(teams.includes(first) && time(atUs) && time(secondUs) &&
    typeof lost==='boolean' && typeof rollback==='boolean')
  schedule(deadlineUs,withdrawUs,reserveUs)
  return {first,atUs,secondUs,deadlineUs,withdrawUs,reserveUs,lost,rollback}
}

function replay(options={},root=os.tmpdir()) {
  const {first,atUs,secondUs,deadlineUs,withdrawUs,reserveUs,lost,rollback} = settings(options)
  const folder = fs.mkdtempSync(path.join(root,'atlas-restart-'))
  try {
    const {file,initial} = setup(folder,deadlineUs,withdrawUs,reserveUs)
    const desk = path.join(folder,'desk.json')
    const save = copy=>fs.writeFileSync(desk,copy,{mode:0o600,flush:true})
    const read = ()=>fs.readFileSync(desk,'utf8')
    save(initial)
    const a = attempt(file,read(),first,()=>atUs)
    save(a.copy)
    if (rollback) save(initial)
    const b = attempt(file,read(),teams.find(t=>t!==first),()=>secondUs)
    const reply = lost && a.result.selected ? hidden('unconfirmed') : a.result
    return {synthetic:true,attempts:[reply,b.result],released:b.released}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function exercise() {
  const alt = {withdrawUs:cut,reserveUs:cut+1,deadlineUs:9000000}
  const jobs = [
    ['Antwort verloren, alte Kopie',{}],
    ['A genau am letzten Start',{atUs:4099999,secondUs:cut}],
    ['A eine Mikrosekunde später',{atUs:4099999,secondUs:cut+1}],
    ['B nach Widerruf von A',alt],
    ['B ohne Zeitreserve',{...alt,secondUs:4380000}],
    ['B nach zusätzlicher Wartezeit',{...alt,secondUs:4380001}]
  ]
  return {synthetic:true,attribution,rows:jobs.map(([name,p])=>({name,...replay(p)}))}
}

function report({rows,attribution}) {
  const labels = {unconfirmed:'Antwort ausgeblieben',spent:'schon vergeben',
    unsupported:'Nachweis reicht nicht',deadline:'Zielzeit verfehlt'}
  const show = r=>r.selected?'über '+r.selected+', Ziel bei '+
    (r.finishUs/1e6).toFixed(6).replace('.',',')+' s':labels[r.reason]
  return ['Freiburg · Neustart mit einer alten Kopie',
    'Je Zeile ein neuer Modellauftrag. Nord prüft zuerst, Süd nach dem Neustart.',
    'A soll bei 8 s am Ziel sein. Beim Wechsel zu B gilt von Anfang an 9 s.',
    ...rows.map(row=>row.name+' · '+row.attempts.map(show).join(' → ')),
    'Ein Eintrag bleibt auch ohne Antwort verbraucht. Er belegt keine tatsächliche Fahrt.',
    'Synthetische Prüfung, keine Navigation oder Abrechnung.',attribution].join('\n')
}

if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  check(!rest.length && ['--bericht','--json'].includes(mode))
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}
module.exports={setup,attempt,replay,exercise,report,attribution,sheet,settings,schedule,time,checkSchedule}
