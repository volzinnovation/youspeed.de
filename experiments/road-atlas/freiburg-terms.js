'use strict'
// Ten independent successor jobs. Each starts from the same synthetic
// cancellation. Team South acts only after reading back a failed North.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {setup,review,cancel,retry,inspect} = require('./freiburg-receipt')
const {attempt,attribution} = require('./freiburg-restart')
const {approve,reissue,reopen,claim} = require('./freiburg-reissue')
const check = ok=>{if (!ok) throw RangeError('Belege beider Aufträge prüfen')}

function history(folder,terms,start) {
  const {file,initial,driver} = setup(folder)
  attempt(file,initial,'north',()=>4000000,driver)
  const request = review(file,driver,initial)
  check(cancel(file,driver,initial,request)==='cancelled')
  const job = [folder,initial,request,terms]
  const paper = path.join(folder,'approved')
  fs.writeFileSync(paper,approve(...job),{flag:'wx',mode:0o600,flush:true})
  const inputs = ()=>[...job,fs.readFileSync(paper,'utf8')]
  reissue(...inputs())

  function read() {
    const next = reopen(...inputs())
    const args = [next.file,next.driver,next.initial]
    check(retry(...args,request)==='stale' && retry(file,driver,initial,request)==='cancelled')
    return inspect(...args,terms)
  }
  let view = read()
  check(view.state==='open' && view.outcomes.every(v=>v===null))
  const attempts = []
  for (const team of ['north','south']) {
    const t = start+attempts.length
    claim(...inputs(),team,()=>t) // Both replies go missing.
    attempts.push(t)
    view = read()
    check(['spent','open'].includes(view.state) && view.outcomes[attempts.length-1]!==null)
    if (view.state==='spent') break
  }
  return {...terms,attempts,outcomes:view.outcomes.slice(0,attempts.length),state:view.state}
}

function exercise(root=os.tmpdir()) {
  const c = 4244000
  const tests = [
    [8000000,null,null],[7999999,null,null],[8000001,null,null],
    [9000000,c,null],[9000000,c+1,null],[9000000,c,c+1],
    [8864000,c,c],[8863999,c,c],[9000000,c+1,c],
    [9000000,c,c+1,4380000]
  ]
  const folder = fs.mkdtempSync(path.join(root,'atlas-terms-'))
  try {
    const rows = tests.map(([deadlineUs,withdrawUs,reserveUs,start=c])=>
      history(fs.mkdtempSync(path.join(folder,'case-')),{deadlineUs,withdrawUs,reserveUs},start))
    return {synthetic:true,attribution,rows}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function report({attribution,rows}) {
  const seconds = t=>t===null?'–':(t/1e6).toFixed(6).replace('.',',')
  const labels = {released:'vergeben',deadline:'zu spät',unsupported:'Beleg fehlt'}
  const lines = rows.map((row,i)=>{
    const times = [row.deadlineUs,row.withdrawUs,row.reserveUs].map(seconds).join(' · ')
    const decisions = row.attempts.map((t,j)=>(j?'Süd ':'Nord ')+seconds(t)+' '+labels[row.outcomes[j]])
    return 'Fall '+(i+1)+' · '+times+' · '+decisions.join(' → ')
  })
  return ['Freiburg · Was gilt für den Ersatzauftrag?',
    'Der erste Auftrag wurde nach dem Versuch bei 4 s storniert. Jeder neue Auftrag hat eine eigene Uhr.',
    'Zielzeit · Widerruf von A · Ersatz B verfügbar · Prüfung der Teams. Alle Zeiten in Sekunden.',
    ...lines,
    'In Fall 4 fehlt der Beleg für A schon bei der Prüfung. In Fall 5 gilt er noch eine Mikrosekunde.',
    'In Fall 6 kommt B erst für Süd infrage. In Fall 10 gilt der Beleg für B genau bis zur Ankunft.',
    'Nur synthetische Modellentscheidungen. Keine Fahrtbestätigung, Navigation oder Abrechnung.',
    attribution].join('\n')
}

module.exports={exercise,report}
if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  if (rest.length || !['--bericht','--json'].includes(mode)) throw RangeError('Nur --bericht oder --json')
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}
