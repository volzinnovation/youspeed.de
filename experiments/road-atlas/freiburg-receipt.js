'use strict'
// Private synthetic assignment. A driver receipt records the desk decision,
// never acceptance by a real driver or permission to depart.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {pathToFileURL} = require('node:url')
const {randomUUID} = require('node:crypto')
const {DatabaseSync} = require('node:sqlite')
const lab = require('./freiburg-restart')
const {readSnapshot} = require('./freiburg-readback')
const check = ok=>{if (!ok) throw RangeError('Fahrerbeleg und Auftrag getrennt prüfen')}

function privateFile(file) {
  const stat = fs.lstatSync(file)
  check(stat.isFile() && !(stat.mode & 0o077))
}

// The retained book contains the ordered decisions and their individual
// editions. Two identical clock readings can still denote separate commits.
function body(db,{job,rows}) {
  const ids = db.prepare('SELECT n,edition FROM main.editions ORDER BY n LIMIT 3').all()
  check(ids.length===rows.length && ids.every((id,i)=>id.n===i+1 && id.edition.length===36))
  return JSON.stringify({driver:2,job,attempts:rows.map((r,i)=>({...r,edition:ids[i].edition}))})
}

function register(driver) {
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
    check(db.prepare('PRAGMA main.user_version').get().user_version===1)
    const snapshot = readSnapshot(db,copy)
    const saved = db.prepare('SELECT paper FROM driver.receipt LIMIT 2').all()
    check(saved.length===1 && saved[0].paper===body(db,snapshot))
    checked = {db,count:snapshot.rows.length,paper:saved[0].paper}
    return snapshot
  }

  // Invoked only after a new row under the existing BEGIN IMMEDIATE.
  // Both journals commit together. Never refresh a stale receipt by reading.
  function advance(db,copy) {
    const snapshot = readSnapshot(db,copy)
    check(checked?.db===db && snapshot.rows.length===checked.count+1)
    db.prepare('INSERT INTO main.editions VALUES(?,?)').run(snapshot.rows.length,randomUUID())
    const write = db.prepare('UPDATE driver.receipt SET paper=? WHERE paper=?')
    check(write.run(body(db,snapshot),checked.paper).changes===1)
    verify(db,copy)
  }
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
    db.prepare('INSERT INTO driver.receipt VALUES(?)').run(body(db,empty))
    book.verify(db,initial)
    db.exec('COMMIT')
    return {file,driver,initial}
  } finally {db.close()}
}

function inspect(file,driver,copy) {
  try {
    privateFile(file)
    const db = new DatabaseSync(file,{readOnly:true})
    try {
      const book = register(driver)
      book.attach(db,true)
      db.exec('PRAGMA query_only=ON; BEGIN')
      const {view,rows} = book.verify(db,copy)
      const outcomes = ['north','south'].map(team=>rows.find(r=>r.team===team)?.reason??null)
      return {state:view.state,outcomes}
    } finally {db.close()}
  } catch {
    // No reliable answer if either source is absent, unavailable or inconsistent.
    return {state:'unknown',outcomes:null}
  }
}

function matrix(root=os.tmpdir()) {
  const folder = fs.mkdtempSync(path.join(root,'atlas-receipt-'))
  try {
    const {file,driver,initial} = setup(folder)
    const times = [[4099999],[4244000],[4244001],[4244002],
      [4099999,4244000],[4099999,4244001],[4099998,4244000]]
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

module.exports={setup,inspect,register,matrix,report}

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
