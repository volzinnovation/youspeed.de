'use strict'
// Local synthetic exercise. One directory per original job, with a fixed
// place for its successor. Never let a delayed retry create a new job.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {createHash,randomUUID} = require('node:crypto')
const {setup,timings,inspect,review,cancel,retry} = require('./freiburg-receipt')
const {attempt,attribution,schedule} = require('./freiburg-restart')
const check = ok=>{if (!ok) throw RangeError('Beide Aufträge getrennt prüfen')}

function files(folder,initial) {
  const s = fs.lstatSync(folder)
  check(s.isDirectory() && !(s.mode & 0o077))
  return {file:path.join(folder,'authority.db'),driver:path.join(folder,'driver.db'),initial}
}

function read({file,driver,initial},terms) {
  const view = inspect(file,driver,initial,terms)
  check(view.state!=='unknown')
  return view
}

function termsOf(input) {
  const fields = ['deadlineUs','withdrawUs','reserveUs']
  check(input && Object.getPrototypeOf(input)===Object.prototype &&
    Reflect.ownKeys(input).length===fields.length &&
    fields.every(key=>Object.hasOwn(input,key) && 'value' in Object.getOwnPropertyDescriptor(input,key)))
  const {deadlineUs,withdrawUs,reserveUs} = input
  schedule(deadlineUs,withdrawUs,reserveUs)
  check(!Object.is(deadlineUs,-0))
  return {deadlineUs,withdrawUs,reserveUs}
}

// Keep the operator's copy separately. The checksum catches accidental
// edits in this local exercise. It does not authenticate the operator.
function slip(id,request,terms) {
  const checksum = createHash('sha256').update(JSON.stringify({id,request,terms})).digest('hex')
  return JSON.stringify({id,terms,checksum})
}

function approve(folder,original,request,terms) {
  const {file,driver} = files(folder,original)
  check(retry(file,driver,original,request)==='cancelled')
  return slip(randomUUID(),request,termsOf(terms))
}

function plan(request,change) {
  if (!change.length) return JSON.parse(request).prior.job
  check(change.length===2)
  const terms = termsOf(change[0]), approval = change[1]
  check(typeof approval==='string' && approval.length<=512)
  let id
  try {id = JSON.parse(approval)?.id} catch {throw RangeError('Ungültige Freigabe')}
  check(typeof id==='string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(id))
  check(approval===slip(id,request,terms))
  return terms
}

// Keep the fixed directory as a second barrier to duplicate creation.
// In the new exercise, crossing two approval slips for identical terms
// must still fail even if the corresponding link was also replaced.
function successor(folder,approval,create) {
  const second = path.join(folder,'second')
  if (create) fs.mkdirSync(second,{mode:0o700})
  if (approval===undefined) return second
  const s = fs.lstatSync(second)
  check(s.isDirectory() && !(s.mode & 0o077))
  const saved = path.join(second,JSON.parse(approval).id) // Validated in plan.
  if (create) fs.mkdirSync(saved,{mode:0o700})
  return saved
}

// Only an explicit operator decision reserves the single slot. A crash
// during creation leaves it occupied for examination, never free to retry.
function reissue(folder,original,request,...change) {
  const {file,driver} = files(folder,original)
  const answer = retry(file,driver,original,request)
  if (answer==='too-late') return null
  check(answer==='cancelled')
  const {deadlineUs,withdrawUs,reserveUs} = plan(request,change)
  const link = path.join(folder,'successor')
  const fd = fs.openSync(link,'wx',0o600)
  try {
    const next = successor(folder,change[1],true)
    const {initial} = setup(next,deadlineUs,withdrawUs,reserveUs)
    check(JSON.parse(initial).job!==JSON.parse(original).job)
    fs.writeFileSync(fd,JSON.stringify({request,initial,approval:change[1]}))
    fs.fsyncSync(fd)
  } finally {fs.closeSync(fd)}
  return reopen(folder,original,request,...change)
}

function reopen(folder,original,request,...change) {
  const {file,driver} = files(folder,original)
  check(retry(file,driver,original,request)==='cancelled')
  const terms = plan(request,change)
  const link = path.join(folder,'successor')
  const s = fs.lstatSync(link)
  check(s.isFile() && !(s.mode & 0o077) && s.size>0 && s.size<=8192)
  const saved = fs.readFileSync(link,'utf8')
  const {initial} = JSON.parse(saved)
  check(saved===JSON.stringify({request,initial,approval:change[1]}))
  const next = files(successor(folder,change[1],false),initial)
  read(next,terms)
  check(JSON.parse(initial).job!==JSON.parse(original).job)
  return next
}

function claim(folder,original,request,terms,approval,team,clock) {
  const agreed = termsOf(terms)
  const {file,driver,initial} = reopen(folder,original,request,agreed,approval)
  return attempt(file,initial,team,clock,driver,agreed)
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

module.exports={reissue,reopen,exercise,report,approve,claim}
if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  if (rest.length || !['--bericht','--json'].includes(mode)) throw RangeError('Nur --bericht oder --json')
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}
