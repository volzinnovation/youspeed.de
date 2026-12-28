'use strict'
// Each row starts with a new approval. There is only one terminal decision.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {time,attribution} = require('./freiburg-restart')
const {preparePair,pairDesk} = require('./freiburg-cutoff')
const check = ok=>{if (!ok) throw RangeError('Beide Stoppbelege getrennt prüfen')}

function trial(deadlineUs,withdrawUs,reserveUs,start,order,root=os.tmpdir()) {
  check(time(start) && typeof order==='string' && [...order].sort().join('')==='ACXY')
  const folder = fs.mkdtempSync(path.join(root,'atlas-supervisors-'))
  try {
    const terms = {deadlineUs,withdrawUs,reserveUs}
    const pair = preparePair(folder,terms)
    const [X,Y] = pair.tickets
    const desk = pairDesk(pair)
    const first = order.match(/[XY]/)[0]
    const papers = {X,Y}
    let samples = 0
    for (const task of order) {
      if (task==='A') desk.register()
      else if (task==='C') desk.claim(()=>{samples++;return start})
      else desk.submit(papers[task])
    }
    const again = pairDesk(JSON.parse(JSON.stringify(pair)))
    const x = again.recover(X), y = again.recover(Y)
    const decision = first==='X'?x:y
    check((first==='X'?y:x)==='conflict' && ['cancelled','too-late'].includes(decision))
    const claim = again.claim(()=>check(false))
    const approved = again.register()==='registered'
    check(samples===Number(order.startsWith('AC')))
    return {...terms,start,order,approved,claim,decision,
      final:decision==='too-late'?'spent':'cancelled',X:x,Y:y,
      missing:again.recover(null),altered:again.recover(papers[first]+' ')}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function exercise(root=os.tmpdir()) {
  const t = 4244000
  const rows = ['ACXY','ACYX','AXCY','CYAX','XYAC','YACX'].map(o=>
    trial(8000000,null,null,t,o,root))
  rows.push(trial(7999999,null,null,t,'ACXY',root),trial(9000000,t,t+1,t,'ACYX',root))
  return {synthetic:true,rows,attribution}
}

function report({rows,attribution}) {
  const name = {cancelled:'gestoppt','too-late':'zu spät',conflict:'anderer Beleg',
    unregistered:'noch nicht erfasst',released:'vergeben',deadline:'Ziel verfehlt',
    unsupported:'Nachweis fehlt'}
  return ['Freiburg · Wer hat zuerst gestoppt?',
    'A erfasst. C prüft für Nord. X und Y melden jeweils einen Stopp.',
    ...rows.map(r=>[r.order,'Ziel '+r.deadlineUs+' µs','Nord '+name[r.claim],
      'X '+name[r.X],'Y '+name[r.Y]].join(' · ')),
    'Ohne genauen Beleg bleibt die Antwort offen. Ein anderer Beleg beweist keinen Empfang.',
    'Nur Modellentscheidungen. Keine Fahrtbestätigung, Navigation oder Abrechnung.',attribution].join('\n')
}

module.exports={trial,exercise,report}
if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  check(!rest.length && ['--bericht','--json'].includes(mode))
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}
