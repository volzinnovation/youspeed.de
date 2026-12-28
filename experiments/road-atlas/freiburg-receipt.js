'use strict'
// Private synthetic assignment. A driver receipt records the desk decision,
// never acceptance by a real driver or permission to depart.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {pathToFileURL} = require('node:url')
const {createHash,randomUUID} = require('node:crypto')
const {DatabaseSync} = require('node:sqlite')
const lab = require('./freiburg-restart')
const {readSnapshot} = require('./freiburg-readback')
const check = ok=>{if (!ok) throw RangeError('Fahrerbeleg und Auftrag getrennt prüfen')}
const validId = id=>typeof id==='string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(id)

function privateFile(file) {
  const stat = fs.lstatSync(file)
  check(stat.isFile() && !(stat.mode & 0o077))
}

// The retained book contains the ordered decisions and their individual
// editions. Two identical clock readings can still denote separate commits.
function record(db,{job,rows}) {
  const ids = db.prepare(`SELECT n,CASE WHEN instr(edition,char(0))=0 THEN edition END AS edition
    FROM main.editions ORDER BY n LIMIT 3`).all()
  check(ids.length===rows.length && ids.every((id,i)=>id.n===i+1 && validId(id.edition)))
  return {driver:2,job,attempts:rows.map((r,i)=>({...r,edition:ids[i].edition}))}
}

function decision(snapshot) {
  return snapshot.view.state==='spent'?'too-late':'cancelled'
}

// Keep the request private. The checksum catches accidental mixing of an
// identifier and a different review. It does not authenticate the reviewer.
function ticket(id,prior,approval) {
  // An absent approval leaves the original ticket bytes unchanged. The
  // successor's ticket cannot itself act as a request for a further job.
  const body = {id,prior,approval}
  const checksum = createHash('sha256').update(JSON.stringify(body)).digest('hex')
  return JSON.stringify({...body,checksum})
}

function journal(driver) {
  let checked
  function attach(db,readOnly=false) {
    privateFile(driver)
    const uri = pathToFileURL(driver).href+(readOnly?'?mode=ro':'?mode=rw')
    db.prepare('ATTACH DATABASE ? AS driver').run(uri)
    for (const name of ['main','driver']) {
      check(db.prepare('PRAGMA '+name+'.journal_mode').get().journal_mode==='delete')
    }
    if (!readOnly) db.exec('PRAGMA driver.synchronous=FULL')
  }

  function verify(db,copy) {
    const version = db.prepare('PRAGMA main.user_version').get().user_version
    check(version===1 || version===2)
    const closed = db.prepare("SELECT 1 FROM main.sqlite_schema WHERE name='cancellation'").get()
    check(!!closed===(version===2))
    const snapshot = readSnapshot(db,copy)
    const prior = record(db,snapshot)
    let paper = JSON.stringify(prior)
    if (version===2) {
      const entries = db.prepare(`SELECT CASE WHEN instr(id,char(0))=0 THEN id END AS id
        FROM main.cancellation LIMIT 2`).all()
      // An approved successor may close even before its first attempt.
      // Its empty history must still match the separate driver receipt.
      check(entries.length===1 && validId(entries[0].id))
      snapshot.cancellation = {id:entries[0].id,decision:decision(snapshot)}
      if (snapshot.view.state==='open') snapshot.view.state='cancelled'
      paper = JSON.stringify({...prior,cancellation:snapshot.cancellation})
    }
    // Compare in SQLite before a text read can truncate an embedded NUL.
    const saved = db.prepare('SELECT paper=? AS matches FROM driver.receipt LIMIT 2').all(paper)
    check(saved.length===1 && saved[0].matches===1)
    checked = {db,count:snapshot.rows.length,paper,version}
    return {...snapshot,prior}
  }

  function replace(db,copy,next) {
    check(checked?.db===db && checked.version===1)
    const write = db.prepare('UPDATE driver.receipt SET paper=? WHERE paper=?')
    check(write.run(JSON.stringify(next),checked.paper).changes===1)
    verify(db,copy)
  }

  // Invoked only after a new row under the existing BEGIN IMMEDIATE.
  // Both journals commit together. Never refresh a stale receipt by reading.
  function advance(db,copy) {
    const snapshot = readSnapshot(db,copy)
    check(checked?.db===db && snapshot.rows.length===checked.count+1)
    db.prepare('INSERT INTO main.editions VALUES(?,?)').run(snapshot.rows.length,randomUUID())
    replace(db,copy,record(db,snapshot))
  }

  // Compare exact bytes inside the same write lock as a competing departure.
  // Even an identical decision at the same time has its own edition.
  function stop(db,copy,request,approved,readOnly=false) {
    let id
    try {id = JSON.parse(request)?.id} catch {throw RangeError('Ungültiger Stornoantrag')}
    check(validId(id))
    const snapshot = verify(db,copy)
    const {prior,cancellation} = snapshot
    if (approved) lab.checkSchedule(snapshot.job,approved.terms)
    const minimum = approved?0:1
    check(prior.attempts.length>=minimum)
    if (request!==ticket(id,prior,approved?.approval)) {
      for (let n=minimum;n<prior.attempts.length;n++) {
        const prefix = {...prior,attempts:prior.attempts.slice(0,n)}
        if (request===ticket(id,prefix,approved?.approval)) return 'stale'
      }
      return 'conflict'
    }
    if (cancellation) return cancellation.id===id?cancellation.decision:'conflict'
    check(!readOnly)

    // Older readers reject version 2. A closed assignment can never look
    // open to them, including when neither team got a release.
    db.exec('PRAGMA main.user_version=2; CREATE TABLE main.cancellation (id TEXT PRIMARY KEY) STRICT')
    db.prepare('INSERT INTO main.cancellation VALUES(?)').run(id)
    const result = decision(snapshot)
    replace(db,copy,{...prior,cancellation:{id,decision:result}})
    return result
  }
  return {attach,verify,advance,stop}
}

// Keep cancellation behind the transaction boundary. The departure writer
// uses only the original register operations.
function register(driver) {
  const {attach,verify,advance} = journal(driver)
  return {attach,verify,advance}
}

function setup(folder,...schedule) {
  const {file,initial} = lab.setup(folder,...schedule)
  const driver = path.join(folder,'driver.db')
  fs.closeSync(fs.openSync(driver,'wx',0o600))
  const db = new DatabaseSync(file)
  try {
    const book = register(driver)
    book.attach(db)
    db.exec('PRAGMA main.synchronous=FULL; BEGIN IMMEDIATE; PRAGMA main.user_version=1; '+
      'CREATE TABLE main.editions (n INTEGER PRIMARY KEY, edition TEXT UNIQUE NOT NULL) STRICT; '+
      'CREATE TABLE driver.receipt (paper TEXT NOT NULL) STRICT')
    const empty = readSnapshot(db,initial)
    check(!empty.rows.length)
    db.prepare('INSERT INTO driver.receipt VALUES(?)').run(JSON.stringify(record(db,empty)))
    book.verify(db,initial)
    db.exec('COMMIT')
    return {file,driver,initial}
  } finally {db.close()}
}

function transaction(file,driver,readOnly,work) {
  privateFile(file)
  const db = new DatabaseSync(file,{readOnly})
  try {
    const book = journal(driver)
    // Attaching the second file can already encounter a competing writer.
    db.exec('PRAGMA busy_timeout=5000')
    book.attach(db,readOnly)
    db.exec(readOnly?'PRAGMA query_only=ON; BEGIN':'PRAGMA synchronous=FULL; BEGIN IMMEDIATE')
    const result = work(db,book)
    db.exec('COMMIT')
    return result
  } finally {db.close()}
}

function review(file,driver,copy) {
  return transaction(file,driver,true,(db,book)=>{
    const {prior,cancellation} = book.verify(db,copy)
    check(prior.attempts.length && !cancellation)
    return ticket(randomUUID(),prior)
  })
}

function cancel(file,driver,copy,request) {
  check(typeof request==='string' && request.length<=4096)
  return transaction(file,driver,false,(db,book)=>book.stop(db,copy,request))
}

// A delayed retry is a read, never the first decision on a second job.
// Even when both sheets have the same visible details, compare assignment
// identity before asking whether the current job has had any attempts.
function retry(file,driver,copy,request) {
  check(typeof request==='string' && request.length<=4096)
  let parsed
  try {parsed = JSON.parse(request)} catch {throw RangeError('Ungültiger Stornoantrag')}
  check(validId(parsed?.id) && validId(parsed?.prior?.job?.id))
  check(request===ticket(parsed.id,parsed.prior))
  return transaction(file,driver,true,(db,book)=>{
    const {prior,cancellation} = book.verify(db,copy)
    if (parsed.prior.job.id!==prior.job.id) return 'stale'
    check(cancellation && request===ticket(cancellation.id,prior))
    return cancellation.decision
  })
}

const teams = ['north','south']
function summary({view,rows,cancellation}) {
  const outcomes = teams.map(team=>rows.find(r=>r.team===team)?.reason??null)
  const result = {state:view.state,outcomes}
  if (cancellation) result.cancellation = cancellation.decision
  return result
}

function inspect(file,driver,copy,terms=undefined) {
  try {
    return transaction(file,driver,true,(db,book)=>{
      const snapshot = book.verify(db,copy)
      if (terms!==undefined) lab.checkSchedule(snapshot.job,terms)
      return summary(snapshot)
    })
  } catch {
    // No reliable answer if either source is absent, unavailable or inconsistent.
    return {state:'unknown',outcomes:null}
  }
}

// Revalidate the original cancellation and saved successor binding on
// every operation. Within the successor transaction, pin both journals
// and the approved schedule before showing a choice or committing it.
function successorDesk(folder,original,request,terms,approval) {
  const {reopen} = require('./freiburg-reissue')
  function run(readOnly,work) {
    const {file,driver,initial} = reopen(folder,original,request,terms,approval)
    return transaction(file,driver,readOnly,(db,book)=>work(db,book,initial))
  }
  function read(id=randomUUID()) {
    check(validId(id))
    return run(true,(db,book,copy)=>{
      const snapshot = book.verify(db,copy)
      lab.checkSchedule(snapshot.job,terms)
      const view = summary(snapshot)
      const remaining = view.state==='open'?teams.filter((_,i)=>view.outcomes[i]===null):[]
      const next = snapshot.cancellation?null:ticket(id,snapshot.prior,approval)
      return {...view,remaining,request:next}
    })
  }
  function answer(saved,readOnly) {
    check(typeof saved==='string' && saved.length<=4096)
    return run(readOnly,(db,book,copy)=>book.stop(db,copy,saved,{terms,approval},readOnly))
  }
  return {read,submit:saved=>answer(saved,false),recover:saved=>answer(saved,true)}
}

function timings() {
  return [[4099999],[4244000],[4244001],[4244002],
    [4099999,4244000],[4099999,4244001],[4099998,4244000]]
}

function matrix(root=os.tmpdir()) {
  const folder = fs.mkdtempSync(path.join(root,'atlas-receipt-'))
  try {
    const {file,driver,initial} = setup(folder)
    const times = timings()
    // Mutually exclusive histories, forked while both files are closed.
    // Drop every reply. Only the pre-claim desk sheet is available on restart.
    function history(clocks,i) {
      const main = path.join(folder,'job-'+i), book = path.join(folder,'record-'+i)
      fs.copyFileSync(file,main)
      fs.copyFileSync(driver,book)
      let copy
      for (const [k,t] of clocks.entries()) {
        copy = lab.attempt(main,initial,k?'south':'north',()=>t,book).copy
      }
      return {main,book,copy}
    }
    const rows = times.map(history)
    const twin = history(times[1],'twin')
    return {synthetic:true,times,
      checks:rows.map(r=>rows.map(other=>inspect(r.main,other.book,initial))),
      weak:rows.map(r=>rows.map(other=>r.copy===other.copy)),
      missing:inspect(rows[1].main,path.join(folder,'absent'),initial),
      twin:inspect(twin.main,rows[1].book,initial),
      joint:inspect(file,driver,initial),attribution:lab.attribution}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function report({checks,weak,missing,twin,joint,attribution}) {
  const names = {open:'offen',spent:'vergeben',unknown:'ungeklärt'}
  const labels = {unsupported:'Beleg fehlt',released:'vergeben',deadline:'zu spät',null:'kein Eintrag'}
  const lines = checks.map((row,i)=>{
    const {state,outcomes} = row[i]
    return 'Fall '+(i+1)+' · Nord '+labels[outcomes[0]]+', Süd '+labels[outcomes[1]]+
      ' · Auftrag '+names[state]
  })
  return ['Freiburg · Fahrerbeleg nach einer verlorenen Antwort',
    'Sieben mögliche Verläufe. Das Leitstellenblatt allein unterscheidet nur zwei Gruppen.',
    ...lines,'Identische Blätter bei '+weak.flat().filter(Boolean).length+' von 49 Paaren.',
    'Unabhängiger Beleg passt bei '+checks.flat().filter(x=>x.outcomes).length+' Paaren.',
    'Fehlender Beleg · '+names[missing.state]+'. Andere Ausgabe zur selben Zeit · '+names[twin.state]+'.',
    'Beide Dateien zurückgesetzt · scheinbar '+names[joint.state]+'. Bei Zweifel nicht erneut vergeben.',
    'Nur Modellentscheidungen. Kein Empfangsnachweis, keine Navigation oder Abrechnung.',attribution].join('\n')
}

module.exports={setup,inspect,register,matrix,report,review,cancel,retry,timings,successorDesk}

if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  if (mode==='--lesen') {
    check(rest.length===2)
    const result = inspect(rest[0],rest[1],fs.readFileSync(0,'utf8'))
    console.log(JSON.stringify(result))
    if (result.state==='unknown') process.exitCode = 1
  } else {
    check(!rest.length && ['--bericht','--json'].includes(mode))
    const result = matrix()
    console.log(mode==='--json'?JSON.stringify(result):report(result))
  }
}
