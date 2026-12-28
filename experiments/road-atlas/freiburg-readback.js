'use strict'
// Historical decision only. No assignment, departure, new observations
// or estimated arrival during readback. The register must be independent.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {DatabaseSync} = require('node:sqlite')
const {setup,attempt,attribution,sheet,settings,schedule,time} = require('./freiburg-restart')
const check = ok=>{if (!ok) throw RangeError('Register und Blatt prüfen')}
const cut = 4244000

// Independent consistency check for the fixed, synthetic restart schedule.
// A (31.3 m at 30 km/h) is always faster if supported. The B evidence
// must last through arrival, even when the target is later than 9 s.
function expected(job,t,previous) {
  if (t<previous) return 'stale'
  const a = (t<3900000 || t>=4100000) && (job.withdrawUs===null || t<job.withdrawUs)
  const b = job.reserveUs!==null && t>=job.reserveUs && t+4620000<=9000000
  if (!a && !b) return 'unsupported'
  return t+(a?3756000:4620000)<=job.deadlineUs?'released':'deadline'
}

// One committed snapshot. Never create an empty replacement register.
// A matching prefix need not identify the outcome, even at full length.
function recover(file,copy) {
  const stat = fs.lstatSync(file)
  check(stat.isFile() && !(stat.mode & 0o077))
  const db = new DatabaseSync(file,{readOnly:true})
  try {
    db.exec('PRAGMA query_only=ON; BEGIN')
    check(db.prepare('PRAGMA main.user_version').get().user_version===0)
    return readSnapshot(db,copy).view
  } finally {db.close()}
}

function readSnapshot(db,copy) {
  const jobs = db.prepare('SELECT * FROM job LIMIT 2').all()
  const rows = db.prepare('SELECT * FROM log ORDER BY n LIMIT 3').all()
  check(jobs.length===1 && rows.length<=2)
  const [job] = jobs
  check(typeof job.id==='string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(job.id))
  schedule(job.deadlineUs,job.withdrawUs,job.reserveUs)
  let last = null
  for (const [i,r] of rows.entries()) {
    check(r.n===i+1 && time(r.atUs) && ['north','south'].includes(r.team) &&
      r.team!==rows[i-1]?.team && last!=='released')
    check(r.reason===expected(job,r.atUs,rows[i-1]?.atUs??0))
    last = r.reason
  }
  const prefix = [0,1,2].find(i=>i<=rows.length && sheet(job,rows.slice(0,i))===copy)
  check(prefix!==undefined)
  return {job,rows,view:{state:last==='released'?'spent':'open',last,stale:prefix<rows.length}}
}

function temporary(root,work) {
  const folder = fs.mkdtempSync(path.join(root,'atlas-readback-'))
  try {return work(folder)} finally {fs.rmSync(folder,{recursive:true})}
}

// The two attempts belong to the existing test scenario. Neither uses
// the result of a read. No response body crosses into the recovery step.
function replay(options={},root=os.tmpdir()) {
  const {first,atUs,secondUs,deadlineUs,withdrawUs,reserveUs,rollback} = settings(options)
  return temporary(root,folder=>{
    const {file,initial} = setup(folder,deadlineUs,withdrawUs,reserveUs)
    let copy = initial
    function step(team,t) {
      const row = attempt(file,copy,team,()=>t)
      copy = rollback?initial:row.copy
      return recover(file,copy)
    }
    return {synthetic:true,checks:[step(first,atUs),step(first==='north'?'south':'north',secondUs)]}
  })
}

// Branch the same empty, closed database into mutually exclusive histories.
// The desk preserves the very same string in all three. No branch is a backup
// that could legitimately be used in place of the authoritative register.
function exercise(root=os.tmpdir()) {
  return temporary(root,folder=>{
    const {file,initial} = setup(folder)
    let saved
    const alternatives = [4099999,cut,cut+1].map(at=>{
      const branch = path.join(folder,at+'.db')
      fs.copyFileSync(file,branch)
      const {copy} = attempt(branch,initial,'north',()=>at)
      saved ??= copy
      check(copy===saved)
      return {current:recover(branch,saved),old:recover(branch,initial)}
    })
    const released = path.join(folder,cut+'.db')
    fs.copyFileSync(file,released)
    const bothRewound = recover(released,initial)
    const withdrawn = replay({withdrawUs:cut,rollback:false},folder).checks
    const reserve = replay({withdrawUs:cut,reserveUs:cut+1,deadlineUs:9000000},folder).checks
    return {synthetic:true,attribution,alternatives,bothRewound,withdrawn,reserve}
  })
}

function report({attribution,alternatives,bothRewound,withdrawn,reserve}) {
  const labels = {released:'vergeben, keine zweite Vergabe',deadline:'offen, Zielzeit verfehlt',
    unsupported:'offen, Nachweis fehlt',null:'offen, kein Eintrag'}
  const show = row=>labels[row.last]+(row.stale?' · Blatt unvollständig':'')
  return ['Freiburg · Nach einer ausgebliebenen Antwort',
    'Drei mögliche Abläufe. Auf jedem gespeicherten Blatt steht nur der Versuch von Nord.',
    'Das Blatt allein reicht nicht. Die Aufsicht liest das unabhängige Register.',
    ...alternatives.map((r,i)=>['Korrektur noch unterwegs','Letzter pünktlicher Start',
      'Eine Mikrosekunde später'][i]+' · '+show(r.current)),
    'Mit der älteren leeren Kopie · '+show(alternatives[1].old),
    'Weitere Modellaufträge mit Widerruf, jeweils vor und nach dem Versuch von Süd',
    'Ohne Ersatz · '+withdrawn.map(show).join(' → '),
    'Mit Ersatz und längerem Zeitfenster · '+reserve.map(show).join(' → '),
    'Beide Dateien zurückgesetzt · '+show(bothRewound)+' trotz möglicher früherer Vergabe.',
    'Bei unklarem Register anhalten und unabhängig klären. Keine erneute Vergabe.',
    'Offen bedeutet nur, dass keine Vergabe eingetragen ist. Es belegt keine freie Fahrt.',
    'Synthetische Prüfung, keine Navigation, Abrechnung oder Fahrtbestätigung.',attribution].join('\n')
}

if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  if (mode==='--lesen') {
    try {
      check(rest.length===1)
      console.log(JSON.stringify(recover(rest[0],fs.readFileSync(0,'utf8'))))
    } catch {
      console.error('Keine verlässliche Auskunft. Blatt und unabhängiges Register prüfen.')
      process.exitCode = 1
    }
  } else if (mode==='--stdin' && !rest.length) {
    const rows = JSON.parse(fs.readFileSync(0,'utf8'))
    check(Array.isArray(rows) && rows.length>=1 && rows.length<=256)
    console.log(JSON.stringify(rows.map(p=>replay(p))))
  } else {
    check(!rest.length && ['--bericht','--json'].includes(mode))
    const result = exercise()
    console.log(mode==='--json'?JSON.stringify(result):report(result))
  }
}
module.exports={recover,replay,exercise,report,readSnapshot}
