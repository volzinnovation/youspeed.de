'use strict'
// Synthetic desk exercise. Discard both the departure and cancellation
// replies. Reopen using only the initial sheet and the retained request.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {setup,timings,inspect,review,cancel} = require('./freiburg-receipt')
const {attempt,attribution} = require('./freiburg-restart')

function exercise(root=os.tmpdir()) {
  const folder = fs.mkdtempSync(path.join(root,'atlas-cancel-'))
  try {
    const times = timings()
    const base = setup(folder)
    const {initial} = base
    // Fork the same unattempted job. A timer alone cannot distinguish
    // the two releases in case 2 and its twin.
    function fork(i) {
      const local = path.join(folder,String(i))
      fs.mkdirSync(local,{mode:0o700})
      const file = path.join(local,'job.db'), driver = path.join(local,'driver.db')
      fs.copyFileSync(base.file,file)
      fs.copyFileSync(base.driver,driver)
      return {local,file,driver}
    }
    const second = fork('twin')
    attempt(second.file,initial,'north',()=>times[1][0],second.driver)
    const sameTime = review(second.file,second.driver,initial)
    let twin
    const rows = times.map((clocks,i)=>{
      const {local,file,driver} = fork(i)
      let earlier
      for (const [j,time] of clocks.entries()) {
        if (j) earlier = review(file,driver,initial)
        attempt(file,initial,j?'south':'north',()=>time,driver)
      }
      const before = inspect(file,driver,initial).state
      if (i===1) twin = cancel(file,driver,initial,sameTime)
      const older = earlier?cancel(file,driver,initial,earlier):null
      const request = review(file,driver,initial)
      const distinct = review(file,driver,initial)
      const saved = path.join(local,'request')
      fs.writeFileSync(saved,request,{mode:0o600,flag:'wx',flush:true})
      cancel(file,driver,initial,request)
      const {state:after,outcomes,cancellation:decision} = inspect(file,driver,initial)
      const retry = cancel(file,driver,initial,fs.readFileSync(saved,'utf8'))
      const other = cancel(file,driver,initial,distinct)
      const next = attempt(file,initial,'south',()=>{
        throw Error('Nach dem Storno darf keine neue Beobachtung erfolgen')
      },driver).result.reason
      return {outcomes,before,after,decision,retry,next,older,other}
    })
    return {synthetic:true,times,rows,twin,attribution}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function report({rows,attribution}) {
  const reason = {deadline:'zu spät',unsupported:'Beleg fehlt',released:'vergeben',null:'kein Eintrag'}
  const labels = {'too-late':'Vergabe bleibt bestehen',cancelled:'Auftrag geschlossen'}
  const lines = rows.map(({outcomes,decision},i)=>
    'Fall '+(i+1)+' · Nord '+reason[outcomes[0]]+', Süd '+reason[outcomes[1]]+' · '+labels[decision])
  return ['Freiburg · Der Stornoantrag kommt später',
    'Die Leitstelle hat keine Antwort erhalten. Sie prüft den Fahrerbeleg und wiederholt den gespeicherten Antrag.',
    ...lines,
    'Bei einer weiteren Entscheidung den alten Antrag zurücklegen und den gesamten Verlauf neu prüfen.',
    'Ein Storno kann eine frühere Vergabe weder aufheben noch eine Fahrt bestätigen.',
    'Nur Modellentscheidungen. Keine Navigation oder Abrechnung.',attribution].join('\n')
}

module.exports={exercise,report}
if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  if (rest.length || !['--bericht','--json'].includes(mode)) throw RangeError('Nur --bericht oder --json')
  const data = exercise()
  console.log(mode==='--json'?JSON.stringify(data):report(data))
}
