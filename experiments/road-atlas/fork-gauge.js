'use strict'
// Instructor follow-up to lines 1 and 2. Only the extra inspection is noisy.
// The original printout, fixed delivery delay and simulator timer stay exact.
const sample = require('./fork-precision.json')
const { createPrecisionReview } = require('./fork-precision.js')
const { createForkPolicy } = require('./fork-policy.js')

function createGauge() {
  const review = createPrecisionReview()({...sample,bridgeUs:sample.bridgeUs-sample.quantumUs})
  const {windows,firstFailure,lastCertified,forkLimitUs} = review
  const [b,u] = windows
  const d = firstFailure.delayUs
  const late = forkLimitUs-d+1
  const compare = createForkPolicy()
  function possible(x,y) {
    return Boolean(compare({schema:'road-fork-policy/1',synthetic:true,idleWatts:0,
      histories:[{clear:'bridge',receivedUs:x+d},{clear:'bypass',receivedUs:y+d}]}).policy)
  }
  // With U always too late for recognition, the very last B stamp
  // is the only negative. Check both extremes against the fixed paths.
  if (lastCertified?.delayUs!==501 || d!==502 || u.firstUs+d<=forkLimitUs ||
      b.lastUs!==late || late-b.firstUs!==999 ||
      !possible(late-1,u.lastUs) || possible(late,u.firstUs))
    throw Error('Die beiden Modellfälle haben sich geändert.')

  function instrument(key,clock,q,phase,jitter) {
    if (!['B','U'].includes(key) || !['vor','nach'].includes(clock) ||
        ![q,phase,jitter].every(Number.isSafeInteger) ||
        q<1 || q>1000 || phase<0 || phase>=q || jitter<0 || jitter>1000)
      throw RangeError('B oder U, vor oder nach, Schritt 1–1000, Phase 0 bis Schritt−1, Fehler 0–1000.')
    const {firstUs,lastUs} = key==='B'?b:u
    const shift = clock==='nach'?d:0
    const half = Math.floor(q/2)
    const display = t=>phase+q*Math.floor((t+shift-phase+half)/q)
    function read(label) {
      // Intersect the expanded inverse rounding cell with the printed interval.
      if (!Number.isSafeInteger(label) || label<600e6 || label>900e6 || (label-phase)%q)
        throw RangeError('Anzeige liegt nicht auf dem Messraster.')
      const lo = label-half-shift
      const first = Math.max(firstUs,lo-jitter)
      const last = Math.min(lastUs,lo+q-1+jitter)
      if (first>last) return null
      const decision = key==='U'?'?':last<late?'G':first>=late?'N':'?'
      return {first,last,decision}
    }
    function counts() {
      // Monotone display and decision. The two extreme readings suffice.
      const bins = {G:0,N:0,'?':0}
      for (let t=firstUs;t<=lastUs;t++) {
        const a = read(display(t-jitter)).decision
        const z = read(display(t+jitter)).decision
        bins[a===z?a:'?']++
      }
      return bins
    }
    return {read,counts}
  }

  function inspect(key,clock,q,phase,jitter,label) {
    // When the clock tag was lost, keep the two intervals separate.
    // Their convex hull could contain stamps that neither clock admits.
    const windows = []
    for (const stage of clock==='offen'?['vor','nach']:[clock]) {
      const row = instrument(key,stage,q,phase,jitter).read(label)
      if (row) windows.push({stage,...row})
    }
    if (!windows.length) throw RangeError('Anzeige passt nicht zum Ausdruck.')
    const answer = windows[0].decision
    return {windows,decision:windows.every(w=>w.decision===answer)?answer:'?'}
  }

  function aligned(clock) {
    const shift = clock==='nach'?d:0
    const steps = []
    for (let q=1;q<=1000;q++) {
      if ((late+shift+Math.floor(q/2))%q===0) steps.push(q)
    }
    return steps
  }

  function trial(jitter) {
    // All uncertain early stamps can imitate the late stamp at late-jitter.
    // Put the lower edge of the final bin exactly at this shared reading.
    const phase = (late-jitter+500)%1000
    const exact = instrument('B','vor',1,0,jitter).counts()
    const fixed = instrument('B','vor',1000,(late+500)%1000,jitter).counts()
    const tuned = instrument('B','vor',1000,phase,jitter).counts()
    const bound = jitter===0?1000:Math.max(0,999-2*jitter)
    if (tuned.G+tuned.N!==bound || exact.G+exact.N!==bound)
      throw Error('Messung und Schranke widersprechen sich.')
    return {jitter,phase,bound,exact,fixed,tuned}
  }

  function report() {
    // At 1 µs resolution the observed label leaves one error radius
    // unknown. A promise before observing a true stamp must allow two.
    const margin = late-1-b.labelUs
    return {synthetic:true,guaranteedDelayUs:lastCertified.delayUs,examinedDelayUs:d,
      firstLateUs:late,alignedBefore:aligned('vor'),alignedAfter:aligned('nach'),
      centre:{stampUs:b.labelUs,maxErrorGivenLabelUs:margin,maxErrorForEveryLabelUs:Math.floor(margin/2)},
      bypass:instrument('U','vor',1,0,0).counts(),
      missingTag:inspect('B','offen',1,0,0,late),
      trials:[0,1,2,10,249,250,499,500].map(trial)}
  }
  return {instrument,inspect,trial,report}
}

function explain(r) {
  const rows = r.trials.map(t=>[t.jitter,t.exact.G+t.exact.N,t.fixed.G+t.fixed.N,
    t.phase,t.tuned.G+t.tuned.N].map(x=>String(x).padStart(9)).join('  '))
  return `Messprotokoll · Synthetisches Planspiel · Keine Fahranweisung
Zeile 1 mit 501 µs Laufzeit braucht keine Nachprüfung.
Bei 502 µs in Zeile 2 entscheidet allein der B-Stempel.
B bis ${r.firstLateUs-1} µs vor der Laufzeit genügt. Ab ${r.firstLateUs} µs scheitert die Regel.
Selbst ein genauer U-Stempel lässt alle ${r.bypass['?']} Fälle offen.

Ohne Angabe der Uhr bleibt selbst die genaue Anzeige ${r.firstLateUs} µs offen.
Vor der Laufzeit ist dieser Wert zu spät. Nach der Laufzeit gehört
er zum rechtzeitigen B-Stempel ${r.missingTag.windows[1].first} µs.

Bei bekannter Uhr genügt eine Frage zum ursprünglichen Stempel.
„Lag B spätestens bei ${r.firstLateUs-1} µs?“
Die Phase verschiebt das Raster. Auf einem Raster von 1000 µs
trennt Phase 999 die Nachbarwerte vor der Laufzeit. Danach braucht
dasselbe Raster Phase 501. Halbe Schritte werden aufgerundet.
Ohne Verschiebung trennen diese Schrittweiten von 1 bis 1000 µs
die Fälle vor der Laufzeit  (${r.alignedBefore.join(', ')})
und nach der Laufzeit       (${r.alignedAfter.join(', ')}).

Wie viele der 1000 B-Stempel klären die Frage bei jedem Messfehler?
Der Fehler liegt vor der Rundung zwischen −J und +J µs.
Spalte 2 nutzt 1 µs. Die beiden gröberen Uhren nutzen 1000 µs.
Die feste Uhr behält Phase 999. Die letzte erhält die neue Phase.

   J (µs)   1-µs-Uhr       fest  Phase (µs)  angepasst
${rows.join('\n')}

Warum lässt sich die letzte Spalte nicht verbessern?
Sei L der erste verspätete Stempel. Ab J = 1 kann L denselben
Messwert L−J liefern wie jeder frühere Stempel ab L−2J.
Wer die Grenze bei L−J setzt, erkennt alle Stempel vor L−2J sicher.

Bei J = 1 können beide Nachbarwerte dieselbe Anzeige erzeugen.
Für drei Stempel ist dann selbst mit dem feinsten Raster ein
unklares Ergebnis möglich. Verschiebt man das Millisekundenraster
um 2 µs nach vorn, erreicht es dieselbe Grenze. Bei den übrigen
997 Stempeln ist die Regel sicher möglich.

Ein Beispiel mit 1 µs Auflösung vor der Laufzeit
Zeigt die Uhr ${r.centre.stampUs} µs, genügt diese Anzeige noch bei J = ${r.centre.maxErrorGivenLabelUs}.
Ist ${r.centre.stampUs} µs der wahre Stempel, klärt jede mögliche Anzeige
die Frage nur bis J = ${r.centre.maxErrorForEveryLabelUs}. Der Fehler kann die Anzeige zuerst nach
oben verschieben. Beim Rückschluss muss man noch einmal J addieren.
Die Zahlen sind keine Wahrscheinlichkeiten.`
}

function main(args) {
  const gauge = createGauge()
  if (!args.length) return console.log(explain(gauge.report()))
  if (args.length===1 && args[0]==='--json') return console.log(JSON.stringify(gauge.report(),null,2))
  const [flag,key,clock,...numbers] = args
  if (flag!=='--pruefen' || numbers.length!==4 || !numbers.every(s=>/^\d+$/.test(s)))
    throw RangeError('Aufruf mit --pruefen B|U vor|nach|offen Schritt Phase Fehler Anzeige (ganze µs).')
  const [q,p,j,label] = numbers.map(Number)
  const {windows,decision} = gauge.inspect(key,clock,q,p,j,label)
  const message = {G:'Gemeinsame Regel möglich.',N:'Keine gemeinsame Regel möglich.',
    '?':'Offen. Die Beobachtung lässt beide Ergebnisse zu.'}
  console.log('Synthetische Zeile 2 · Keine Fahranweisung')
  for (const row of windows)
    console.log(`Messung ${row.stage} der Laufzeit · Ursprünglicher ${key}-Stempel ${row.first} bis ${row.last} µs.`)
  console.log(message[decision])
}

module.exports = {createGauge}
if (require.main===module) {
  try { main(process.argv.slice(2)) } catch (error) {
    console.error(error.message)
    process.exitCode = 2
  }
}
