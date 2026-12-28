'use strict'
// Synthetic supervisor exercise. A missing reply never frees an attempt.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {setup,review,cancel,retry,successorDesk} = require('./freiburg-receipt')
const {attempt,time,attribution} = require('./freiburg-restart')
const {approve,reissue,claim} = require('./freiburg-reissue')
const check = ok=>{if (!ok) throw RangeError('Beide Aufträge und Belege prüfen')}

function trial(deadlineUs,withdrawUs,reserveUs,start,count,root=os.tmpdir()) {
  check([0,1,2].includes(count) && time(start) && (count!==2 || time(start+1)))
  const folder = fs.mkdtempSync(path.join(root,'atlas-close-'))
  try {
    const {file,initial,driver} = setup(folder)
    attempt(file,initial,'north',()=>4000000,driver)
    const request = review(file,driver,initial)
    check(cancel(file,driver,initial,request)==='cancelled')
    const terms = {deadlineUs,withdrawUs,reserveUs}
    const input = [folder,initial,request,terms]
    const job = [...input,approve(...input)]
    reissue(...job)
    const desk = successorDesk(...job)
    const attempts = []
    let view = desk.read()
    for (const team of ['north','south'].slice(0,count)) {
      check(view.remaining.includes(team))
      const t = start+attempts.length
      claim(...job,team,()=>t) // Lose the answer. Reopen both records.
      attempts.push(t)
      view = desk.read()
      check(view.outcomes[attempts.length-1]!==null)
      if (view.state==='spent') break
    }

    // Keep only the request made for the exact review the operator saw.
    const saved = path.join(folder,'stop')
    fs.writeFileSync(saved,view.request,{flag:'wx',mode:0o600,flush:true})
    desk.submit(view.request) // Lose this answer too.
    const restarted = successorDesk(...job)
    const replay = restarted.recover(fs.readFileSync(saved,'utf8'))
    const closed = restarted.read()
    const original = retry(file,driver,initial,request)
    const {state,remaining} = view
    const decision = closed.cancellation
    check(original==='cancelled' && decision===replay &&
      decision===(state==='spent'?'too-late':'cancelled') &&
      closed.state===(state==='spent'?'spent':'cancelled') &&
      !closed.remaining.length && closed.request===null &&
      closed.outcomes.every((r,i)=>r===view.outcomes[i]))
    return {...terms,start,count,attempts,outcomes:view.outcomes.slice(0,attempts.length),
      state,remaining,decision,replay,final:closed.state,original}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function exercise(root=os.tmpdir()) {
  const t = 4244000
  const cases = [
    [9000000,t,t+1,0],[9000000,t,t+1,1],[9000000,t,t+1,2],
    [8864000,t,t+1,2],[9000000,t,null,2],[8000000,null,null,2]
  ]
  const rows = cases.map(([deadline,w,b,n])=>trial(deadline,w,b,t,n,root))
  return {synthetic:true,rows,attribution}
}

function report({rows,attribution}) {
  const labels = {north:'Nord',south:'Süd',unsupported:'Beleg fehlt',released:'vergeben',
    deadline:'zu spät',open:'offen',spent:'vergeben'}
  const lines = rows.map((row,i)=>{
    const history = row.outcomes.map((v,j)=>(j?'Süd ':'Nord ')+labels[v]).join(' → ')
    const available = row.remaining.map(k=>labels[k]).join(' und ')
    return ['Fall '+(i+1),history||'vor der ersten Prüfung','Auftrag '+labels[row.state],
      available?'Noch am Zug · '+available:'Kein Versuch übrig',
      row.decision==='cancelled'?'storniert':'Storno zu spät'].join(' · ')
  })
  return ['Freiburg · Wer darf den Ersatzauftrag noch prüfen?',
    'Nord prüft bei 4,244000 s, Süd eine Mikrosekunde später. Alle Antworten gehen verloren.',
    'Die Aufsicht liest beide Belege vor dem Storno. Jeder Fall beginnt von vorn.',
    ...lines,
    'In Fall 4 kommt B eine Mikrosekunde zu spät. In Fall 5 fehlt der Ersatz.',
    'Vor dem Storno steht in beiden Fällen „offen“, doch kein Team hat einen weiteren Versuch.',
    'Alle sechs Stornoantworten lassen sich wieder auslesen. Der erste Auftrag bleibt storniert.',
    'Nur Modellentscheidungen. Keine Fahrtbestätigung, Navigation oder Abrechnung.',
    attribution].join('\n')
}

module.exports={trial,exercise,report}
if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  check(!rest.length && ['--bericht','--json'].includes(mode))
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}
