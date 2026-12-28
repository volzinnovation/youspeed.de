'use strict'
// Private dispatch rehearsal. A command selects a tick index, not a phase.
// Asking for a better reading takes time while the timer keeps running.
const { readFileSync } = require('node:fs')
const { createTimerReview } = require('./fork-timer.js')
const fixture = require('./fork-dock.json')

function createReleaseReview() {
  const schedule=createTimerReview()
  return function decide(input) {
    const keys=['dock','stepUs','firstUs','lastUs','errorUs','delayUs','readUs']
    if (!input || Object.keys(input).length!==keys.length || !keys.every(k=>Object.hasOwn(input,k)))
      throw RangeError('Expected dock, timer, phase interval and readback duration')
    const {dock,stepUs,firstUs,lastUs,errorUs,delayUs,readUs}=input
    const base=schedule({dock,stepUs,phaseUs:firstUs,errorUs,delayUs})
    if (!Number.isSafeInteger(lastUs) || lastUs<firstUs || lastUs>=stepUs ||
        !Number.isSafeInteger(readUs) || readUs<0 || readUs>60e6)
      throw RangeError('Expected a nonwrapping phase interval and a readback up to 60 s')

    function cover(ready) {
      // The earliest possible firing must follow the answer, equality allowed.
      const windows=base.nominalHoldRangesUs.map(([a,b])=>[Math.max(a,ready+errorUs),b])
      const bands=[]
      for (let left=firstUs;left<=lastUs;) {
        // For each window, later ticks shift the covered phases to the left.
        // Its first usable tick therefore covers the longest prefix.
        let right=left-1
        for (const [a,b] of windows) {
          const tick=Math.max(0,Math.ceil((a-left)/stepUs))
          right=Math.max(right,Math.min(lastUs,b-tick*stepUs))
        }
        if (right<left) return {missingUs:left,bands:[]}
        // On this entire band maximize the remaining symmetric margin.
        // The two grid points around the centre suffice for each window.
        let best=null
        for (const [a,b] of windows) {
          const centre=Math.floor((a+b-left-right)/(2*stepUs))
          for (const tick of [centre,centre+1]) {
            if (tick<0) continue
            const lo=left+tick*stepUs, hi=right+tick*stepUs
            const spareUs=Math.min(lo-a,b-hi)
            if (spareUs>=0 && (!best || spareUs>best.spareUs || spareUs===best.spareUs && tick<best.tick))
              best={tick,spareUs,holdRangeUs:[lo,hi]}
          }
        }
        if (!best) throw Error('Expected a tick covering the selected interval')
        bands.push({firstUs:left,lastUs:right,...best})
        left=right+1
      }
      return {missingUs:null,bands}
    }

    const now=cover(0)
    const result={synthetic:true,branch:base.branch,decision:'withhold',command:null,
      maxReadUs:null,missingUs:now.missingUs,afterRead:[]}
    if (now.missingUs!==null) return {...result,reason:'impossible-phase'}
    if (now.bands.length===1) return {...result,decision:'issue',command:now.bands[0]}

    // A longer read can only remove ticks. Find the last instant when
    // observing the phase can still help for every possible reading.
    let lo=0, hi=base.nominalHoldRangesUs.at(-1)[1]+1
    while (hi-lo>1) {
      const mid=Math.floor((lo+hi)/2)
      if (cover(mid).missingUs===null) lo=mid
      else hi=mid
    }
    const later=cover(readUs)
    if (later.missingUs!==null)
      return {...result,reason:'answer-too-late',missingUs:later.missingUs,maxReadUs:lo}
    return {...result,decision:'read',maxReadUs:lo,afterRead:later.bands}
  }
}

function examples(decide) {
  const [a,,c]=fixture.histories
  const input={dock:{...fixture,histories:[a,c]},stepUs:60,firstUs:0,lastUs:59,
    errorUs:10,delayUs:20,readUs:100}
  return {input,blind:decide(input),late:decide({...input,readUs:101}),
    narrowed:decide({...input,lastUs:49}),finer:decide({...input,stepUs:30,lastUs:29})}
}

function explain({blind,late,narrowed,finer}) {
  const [first,second]=blind.afterRead
  return `Ost · Synthetisches Planspiel · Keine Fahranweisung
Die Uhr läuft ab Ankunft. Der erste Impuls trägt die Nummer 0.
Zeitfehler ±10 µs und bis zu 20 µs Zusatzdauer sind eingerechnet.
Bei 60 µs Takt sind 0 bis 59 µs Versatz möglich. Für jeden Versatz
passt ein Impuls. Eine gemeinsame Nummer fehlt. Zusage zurückhalten.

Nachmessung bis einschließlich ${blind.maxReadUs} µs nach Ankunft
Eine Frage reicht. Liegt der Versatz unter ${second.firstUs} µs?
Ja  → Impuls ${first.tick}   Nein → Impuls ${second.tick}

Dauert die Antwort 101 µs, ist es bei ${late.missingUs} µs Versatz womöglich
schon zu spät. Keine Zusage für die gesamte Gruppe.

Ist 0–49 µs bereits belegt, passt Impuls ${narrowed.command.tick} ohne Rückfrage.
Bei 30 µs Takt passt Impuls ${finer.command.tick} für alle 30 Versätze.
Zusätzlicher Spielraum in beide Richtungen beträgt dann ${finer.command.spareUs} µs.`
}

function card(input,result) {
  const {stepUs,firstUs,lastUs,errorUs,delayUs,readUs}=input
  const {decision,branch,command,maxReadUs,missingUs,afterRead}=result
  const lines=[
    'Ost · Synthetisches Planspiel · Keine Fahranweisung',
    `${branch==='bridge'?'Brücke':'Umweg'} · Takt ${stepUs} µs · Versatz ${firstUs}–${lastUs} µs`,
    `Zeitfehler ±${errorUs} µs · Zusatzdauer 0–${delayUs} µs`
  ]
  if (decision==='withhold') {
    lines.push('Keine Zusage.')
    if (maxReadUs===null)
      lines.push(`Schon bei bekanntem Versatz von ${missingUs} µs fehlt eine passende Zeit.`)
    else lines.push(`Nachmessung in ${readUs} µs dauert zu lange. Grenze ${maxReadUs} µs.`,
      `Bei ${missingUs} µs Versatz kann die Antwort zu spät eintreffen.`)
  } else {
    if (command) lines.push('Ein gemeinsamer Impuls genügt.')
    else lines.push(`Erst nachmessen. Antwort binnen ${readUs} µs ab Ankunft.`,
      maxReadUs===readUs?'Bei späterer Antwort keine Zusage.':
        `Spätere Antwort? Tabelle verwerfen. Neuplanung bis ${maxReadUs} µs möglich.`,
      'Bleibt der Bereich unklar, keine Zusage.')
    lines.push('Die Zählung beginnt bei Ankunft mit Impuls 0.')
    for (const row of command?[command]:afterRead)
      lines.push(`Versatz ${row.firstUs}–${row.lastUs} µs → Impuls ${row.tick} · Reserve ±${row.spareUs} µs`)
  }
  return lines.join('\n')
}

module.exports={createReleaseReview}
if (require.main===module) {
  const args=process.argv.slice(2)
  try {
    if (args.length>1 || args.length && !['--bericht','--stdin','--karte'].includes(args[0]))
      throw RangeError('Bitte ohne Option, mit --bericht, --karte oder --stdin starten.')
    const decide=createReleaseReview()
    if (['--stdin','--karte'].includes(args[0])) {
      const input=JSON.parse(readFileSync(0,'utf8'))
      const result=decide(input)
      console.log(args[0]==='--karte'?card(input,result):JSON.stringify(result,null,2))
    } else {
      const result=examples(decide)
      console.log(args[0]==='--bericht'?explain(result):JSON.stringify(result,null,2))
    }
  } catch (error) {
    console.error(error.message)
    process.exitCode=2
  }
}
