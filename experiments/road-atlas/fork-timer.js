'use strict'
// Private controller exercise. A phase is measured from the first gate tick.
// Timing errors are unknown when a command is chosen. No physical actuator.
const { readFileSync } = require('node:fs')
const { createDockReview } = require('./fork-dock.js')
const fixture = require('./fork-dock.json')

function phases(windows,step) {
  // Project each inclusive interval of nominal holds onto one timer period.
  // An interval crossing zero gives two ranges. Count overlaps only once.
  const ranges=[]
  for (const [first,last] of windows) {
    if (last-first+1>=step) return [[0,step-1]]
    const a=first%step, b=last%step
    if (a>b) ranges.push([0,b],[a,step-1])
    else ranges.push([a,b])
  }
  const merged=[]
  for (const [a,b] of ranges.sort((x,y)=>x[0]-y[0])) {
    const tail=merged.at(-1)
    if (tail && a<=tail[1]+1) tail[1]=Math.max(tail[1],b)
    else merged.push([a,b])
  }
  return merged
}

function createTimerReview() {
  const review=createDockReview()
  return function schedule(input) {
    const keys=['dock','stepUs','phaseUs','errorUs','delayUs']
    if (!input || Object.keys(input).length!==keys.length || !keys.every(k=>Object.hasOwn(input,k)))
      throw RangeError('Expected dock and timer settings')
    const {dock,stepUs,phaseUs,errorUs,delayUs}=input
    if (![stepUs,phaseUs,errorUs,delayUs].every(x=>Number.isSafeInteger(x) && x>=0 && x<=60e6) ||
        stepUs<1 || phaseUs>=stepUs)
      throw RangeError('Expected integer microseconds up to 60 s and a phase within a positive period')
    const base=review(dock)
    const {firstGateUs,firstDockUs,lastGateUs}=base

    function fit(radius) {
      // Every intermediate effective hold is possible. The entire envelope
      // must fit in one common window, even if its endpoints both pass.
      const windows=base.common.windows.map(w=>[
        w.firstUs-firstGateUs+radius,w.lastUs-firstGateUs-radius-delayUs
      ]).filter(([a,b])=>a<=b)
      let hold=null
      for (const [a,b] of windows) {
        const tick=a+(phaseUs-a%stepUs+stepUs)%stepUs
        if (tick<=b) { hold=tick; break }
      }
      const phaseRanges=phases(windows,stepUs)
      const count=phaseRanges.reduce((n,[a,b])=>n+b-a+1,0)
      return {hold,windows,phaseRanges,count}
    }

    // Increasing the radius only removes commands. The same monotonicity
    // need not hold for different timer periods.
    function limit(ok) {
      let lo=-1, hi=lastGateUs-firstGateUs+1
      while (hi-lo>1) {
        const mid=Math.floor((lo+hi)/2)
        if (ok(fit(mid))) lo=mid
        else hi=mid
      }
      return lo<0?null:lo
    }

    const {hold,windows,phaseRanges,count}=fit(errorUs)
    const result=!base.common.count?'no-common-release':!count?'timing-loss':
      hold===null?'grid-miss':'scheduled'
    const maxErrorThisPhaseUs=limit(r=>r.hold!==null)
    let plan=null
    if (hold!==null) {
      // The earliest command may have less tolerance than a later one.
      const [a,b]=windows.find(([a,b])=>a<=hold && hold<=b)
      plan={holdUs:hold,maxErrorAtHoldUs:errorUs+Math.min(hold-a,b-hold),
        mostTolerantHoldUs:fit(maxErrorThisPhaseUs).hold,
        gateRangeUs:[firstGateUs+hold-errorUs,firstGateUs+hold+errorUs],
        dockRangeUs:[firstDockUs+hold-errorUs,firstDockUs+hold+errorUs+delayUs]}
    }
    return {synthetic:true,branch:base.branch,result,stepUs,phaseUs,errorUs,delayUs,
      nominalHoldRangesUs:windows,phaseRangesUs:phaseRanges,phaseCount:count,
      everyPhase:count===stepUs,plan,
      maxErrorThisPhaseUs,
      maxErrorEveryPhaseUs:limit(r=>r.count===stepUs)}
  }
}

function examples(schedule) {
  const [a,,c]=fixture.histories
  const medium={dock:{...fixture,histories:[a,c]},stepUs:100,phaseUs:0,errorUs:10,delayUs:20}
  // Two disconnected hold ranges [0,49] and [250,299].
  const split={...medium,errorUs:0,delayUs:0,phaseUs:50,dock:{...fixture,histories:[
    {lostUs:899999750,restoredUs:899999950},{lostUs:900000000,restoredUs:null}
  ]}}
  const bridge=schedule({dock:{...fixture,branch:'bridge',histories:[null]},
    stepUs:1000000,phaseUs:0,errorUs:1000000,delayUs:10000000})
  return {input:medium,bridge,miss:schedule(medium),aligned:schedule({...medium,phaseUs:50}),
    shorter:schedule({...medium,stepUs:60}),split:schedule(split),faster:schedule({...split,stepUs:99})}
}

function explain({miss,aligned,shorter,split,faster,bridge}) {
  const range=pair=>pair.join('–')
  return `Ost · Synthetisches Planspiel · Keine Fahranweisung
Am Prüfpunkt bleibt nur eine Entscheidung. Wann soll der Zeitgeber auslösen?
In den Fällen A und C passen 100–199 µs Wartezeit. Der Zeitgeber kann
10 µs zu früh oder zu spät auslösen. Dazu kommen bis zu 20 µs Verzögerung.
Damit bleiben ${range(miss.nominalHoldRangesUs[0])} µs für den eingestellten Wert.

Ein Takt von 100 µs ab Ankunft verfehlt das Fenster. Bei 50 µs Versatz
passt dagegen ein Wert von ${aligned.plan.holdUs} µs. Bei 60 µs Takt gelingt die Wahl
für alle ${shorter.phaseCount} möglichen Versätze, wenn der Versatz vorher bekannt ist.

Zweites Beispiel ohne Zeitfehler. Zwei getrennte Fenster decken zusammen
alle ${split.phaseCount} Versätze bei 100 µs Takt. Der schnellere Takt von 99 µs deckt
nur ${faster.phaseCount} ab. Bei 50 oder 51 µs Versatz fehlt eine passende Zeit.

Eigener Modelllauf auf der Brücke mit durchgehender Freigabe und bis
zu 10 s zusätzlicher Fahrzeit. Bei Sekundentakt erlaubt der erste
passende Wert von ${bridge.plan.holdUs/1e6} s nur 1 s Abweichung. Ein Wert von
${bridge.plan.mostTolerantHoldUs/1e6} s verkraftet dagegen bis zu ${bridge.maxErrorThisPhaseUs/1e6} s Abweichung in beide Richtungen.`
}

module.exports={createTimerReview}
if (require.main===module) {
  const args=process.argv.slice(2)
  if (args.length && (args.length!==1 || !['--stdin','--bericht'].includes(args[0]))) {
    console.error('Bitte ohne Option, mit --bericht oder mit --stdin starten.')
    process.exitCode=2
  } else {
    const schedule=createTimerReview()
    const result=args[0]==='--stdin'?schedule(JSON.parse(readFileSync(0,'utf8'))):examples(schedule)
    console.log(args[0]==='--bericht'?explain(result):JSON.stringify(result,null,2))
  }
}
