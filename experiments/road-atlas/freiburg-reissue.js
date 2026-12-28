'use strict'
// Local synthetic exercise. One directory per original job, with a fixed
// place for its successor. Never let a delayed retry create a new job.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {setup,timings,inspect,review,cancel,retry} = require('./freiburg-receipt')
const {attempt,attribution} = require('./freiburg-restart')
const check = ok=>{if (!ok) throw RangeError('Beide Aufträge getrennt prüfen')}

function files(folder,initial) {
  const s = fs.lstatSync(folder)
  check(s.isDirectory() && !(s.mode & 0o077))
  return {file:path.join(folder,'authority.db'),driver:path.join(folder,'driver.db'),initial}
}

function read({file,driver,initial}) {
  const view = inspect(file,driver,initial)
  check(view.state!=='unknown')
  return view
}

// Only an explicit operator decision reserves the single slot. A crash
// during creation leaves it occupied for examination, never free to retry.
function reissue(folder,original,request) {
  const {file,driver} = files(folder,original)
  const answer = retry(file,driver,original,request)
  if (answer==='too-late') return null
  check(answer==='cancelled')
  const {deadlineUs,withdrawUs,reserveUs} = JSON.parse(request).prior.job
  const link = path.join(folder,'successor')
  const fd = fs.openSync(link,'wx',0o600)
  try {
    const next = path.join(folder,'second')
    fs.mkdirSync(next,{mode:0o700})
    const {initial} = setup(next,deadlineUs,withdrawUs,reserveUs)
    check(JSON.parse(initial).job!==JSON.parse(original).job)
    fs.writeFileSync(fd,JSON.stringify({request,initial}))
    fs.fsyncSync(fd)
  } finally {fs.closeSync(fd)}
  return reopen(folder,original,request)
}

function reopen(folder,original,request) {
  const {file,driver} = files(folder,original)
  check(retry(file,driver,original,request)==='cancelled')
  const link = path.join(folder,'successor')
  const s = fs.lstatSync(link)
  check(s.isFile() && !(s.mode & 0o077) && s.size>0 && s.size<=8192)
  const saved = fs.readFileSync(link,'utf8')
  const {initial} = JSON.parse(saved)
  check(saved===JSON.stringify({request,initial}))
  const next = files(path.join(folder,'second'),initial)
  read(next)
  check(JSON.parse(initial).job!==JSON.parse(original).job)
  return next
}

function history(folder,clocks) {
  const first = setup(folder)
  const {file,initial,driver} = first
  for (const [i,t] of clocks.entries()) attempt(file,initial,i?'south':'north',()=>t,driver)
  const saved = path.join(folder,'request')
  fs.writeFileSync(saved,review(file,driver,initial),{flag:'wx',mode:0o600,flush:true})
  const request = ()=>fs.readFileSync(saved,'utf8')
  cancel(file,driver,initial,request()) // Discard the first answer.
  const prior = read(first).state
  const next = reissue(folder,initial,request())
  const row = {prior,replacement:!!next,retry:retry(file,driver,initial,request()),cross:null,
    after:null,fresh:null,final:null}
  if (!next) return row
  row.cross = retry(next.file,next.driver,next.initial,request())
  check(read(next).outcomes.every(v=>v===null))

  // A new timed exercise with its own origin, not a rewind of job one.
  attempt(next.file,next.initial,'north',()=>4244000,next.driver) // Lose reply.
  const again = reopen(folder,initial,request())
  const args = [again.file,again.driver,again.initial]
  row.after = retry(...args,request())
  row.fresh = cancel(...args,review(...args))
  row.final = read(again).state
  return row
}

function exercise(root=os.tmpdir()) {
  const folder = fs.mkdtempSync(path.join(root,'atlas-reissue-'))
  try {
    const times = timings()
    const rows = times.map(clocks=>history(fs.mkdtempSync(path.join(folder,'case-')),clocks))
    return {synthetic:true,times,rows,attribution}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function report({rows,attribution}) {
  const lines = rows.map((row,i)=>{
    const closed = row.prior==='cancelled' && row.retry==='cancelled'
    const second = row.replacement && row.cross==='stale' && row.after==='stale' &&
      row.fresh==='too-late' && row.final==='spent'
    check(closed?second:row.prior==='spent' && row.retry==='too-late' && !row.replacement)
    return 'Fall '+(i+1)+(closed?' · Alt storniert · Neu vergeben · Neues Storno zu spät':
      ' · Alt bereits vergeben · Kein Ersatzauftrag')
  })
  return ['Freiburg · Gleicher Fahrer, gleicher Zeitrahmen, neuer Auftrag',
    'Jeder Ersatzauftrag hat eine eigene Uhr. Nord prüft bei 4,244000 s für das Ziel bei 8 s.',
    ...lines,
    'Der alte Antrag bestätigt nur das frühere Ergebnis. Auch nach dem Neustart zählt die neue Vergabe.',
    'Nur Modellentscheidungen. Kein Nachweis einer Fahrt, keine Navigation oder Abrechnung.',
    attribution].join('\n')
}

module.exports={reissue,reopen,exercise,report}
if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  if (rest.length || !['--bericht','--json'].includes(mode)) throw RangeError('Nur --bericht oder --json')
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}
