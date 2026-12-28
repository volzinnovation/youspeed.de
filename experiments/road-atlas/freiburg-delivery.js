'use strict'
// Synthetic supervisor exercise. Discard the replies and check the same
// two tickets after opening the desk again for each operation.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {time,attribution} = require('./freiburg-restart')
const {preparePair,deliveryDesk} = require('./freiburg-cutoff')
const check = ok=>{if (!ok) throw RangeError('Eingang und Entscheidung getrennt prüfen')}

function trial(deadlineUs,withdrawUs,reserveUs,start,order,root=os.tmpdir()) {
  check(time(start) && typeof order==='string' && [...order].sort().join('')==='ACXY')
  const folder = fs.mkdtempSync(path.join(root,'atlas-delivery-'))
  try {
    const terms = {deadlineUs,withdrawUs,reserveUs}
    const pair = preparePair(folder,terms)
    const [X,Y] = pair.tickets
    const papers = {X,Y}
    const [winner,other] = order.match(/[XY]/g).map(key=>papers[key])
    const saved = JSON.stringify(pair)
    const reopen = ()=>deliveryDesk(JSON.parse(saved))
    let before, after, samples = 0
    for (const task of order) {
      if (task==='A') reopen().register()
      else if (task==='C') reopen().claim(()=>{samples++;return start})
      else if (papers[task]===winner) reopen().submit(winner)
      else {
        before = reopen().recover(other)
        reopen().submit(other)
        after = reopen().recover(other)
      }
    }
    const first = reopen().recover(winner)
    reopen().submit(other)
    reopen().submit(winner)
    const retry = reopen().recover(other)
    const approved = reopen().register()==='registered'
    const claim = reopen().claim(()=>check(false))
    const decision = first.answer
    check(samples===Number(order.startsWith('AC')))
    check(['cancelled','too-late'].includes(decision) && first.receipt==='recorded')
    return {...terms,start,order,approved,claim,decision,
      final:decision==='too-late'?'spent':'cancelled',
      X:reopen().recover(X).answer,Y:reopen().recover(Y).answer,
      missing:reopen().recover(null).answer,altered:reopen().recover(other+' ').answer,
      before,after,first,retry}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function exercise(root=os.tmpdir()) {
  const rows = ['ACXY','ACYX','AXCY','YCXA'].map(o=>trial(8000000,null,null,4244000,o,root))
  return {synthetic:true,rows,attribution}
}

function report({rows,attribution}) {
  const label = {recorded:'belegt',unconfirmed:'offen',unknown:'unklar',
    cancelled:'gestoppt','too-late':'zu spät',conflict:'anderer Beleg'}
  return ['Freiburg · Ist auch die zweite Meldung angekommen?',
    'A erfasst. C prüft für Nord. X und Y melden jeweils einen Stopp.',
    ...rows.map(({order,first,before,after,retry})=>{
      const [a,b] = order.match(/[XY]/g)
      return [order,a+' '+label[first.answer],b+' '+label[after.answer],
        'Eingang vor Abgabe '+label[before.receipt],'danach '+label[after.receipt],
        'nach Wiederholung '+label[retry.receipt]].join(' · ')
    }),
    'Der Eingang belegt mindestens eine Meldung am Schalter. Der Rückweg bleibt offen.',
    'Nur Modellentscheidungen. Keine Fahrtbestätigung, Navigation oder Abrechnung.',attribution].join('\n')
}

module.exports={trial,exercise,report}
if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  check(!rest.length && ['--bericht','--json'].includes(mode))
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}
