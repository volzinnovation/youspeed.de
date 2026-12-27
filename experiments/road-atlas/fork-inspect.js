'use strict'
// Instructor side only. Hand out stdout from --blatt, never this source.
const { createInterface } = require('node:readline')
const sample = require('./fork-precision.json')
const cards = [
  [603419000,603420000,501],
  [603419000,603420000,502],
  [603420000,603420000,0],
  [603421000,603421000,0],
  [603419000,605796000,0],
  [603420000,605796000,0]
]
const seconds = us=>(us/1e6).toFixed(6).replace('.',',')
const stamp = us=>seconds(us).slice(0,-3)

function sheet() {
  const rows=cards.map(([b,u,d],i)=>`  ${i+1}     ${stamp(b)}     ${stamp(u)}    ${String(d).padStart(3)}      ______`)
  return `Eine Gabelung, zwei Protokolle · Synthetisches Planspiel
Keine Fahranweisung. Alle Zeiten gelten nur im Modell.

Ein Simulator prüft zwei mögliche Abläufe. Nur eine Meldung trifft
je Lauf ein. Sie gibt genau einen Zweig frei, Brücke B oder Umweg U.
Eine gemeinsame Regel muss in beiden Abläufen den richtigen Zweig
rechtzeitig wählen. Ohne Meldung bleiben die Abläufe ununterscheidbar.

Bis 603,420000 s muss die Wahl fallen. Bei Gleichstand zählt die
Meldung zuerst. Ohne Nachricht darf die Regel einen Zweig festlegen.
Am Kontrollpunkt ist die passende Freigabe trotzdem Pflicht.
Die Frist für ihren Eingang endet für B bei 657,640800 s, für U bei
605,796000 s. Für Wartezeit fällt im Modell keine Energie an.

Je Zeile liegen zwei Laborprotokolle vor. Die Uhr im Gerät arbeitet
mit ganzen Mikrosekunden. Der Ausdruck rundet auf die nächste
Millisekunde, bei genau einer halben nach oben. Zu jedem ungerundeten
Stempel kommt die feste Laufzeit d hinzu. Die Stempel können unabhängig
voneinander jeden passenden Wert annehmen.

  Nr.   B in s      U in s     d in µs   Wahl
${rows.join('\n')}

Welche Aussage trägt der Ausdruck? Wähle pro Zeile ein Kürzel.

 G    Eine gemeinsame Regel deckt alle passenden Stempelpaare ab.
 N    Bei keinem passenden Stempelpaar kann eine Regel beide Läufe decken.
 B    Es kommt darauf an. Nur der genaue B-Stempel klärt es immer.
 U    Es kommt darauf an. Nur der genaue U-Stempel klärt es immer.
 ?B   Es kommt darauf an. Kein Stempel allein genügt immer. Ich prüfe B.
 ?U   Es kommt darauf an. Kein Stempel allein genügt immer. Ich prüfe U.

Du darfst höchstens einen Stempel je Zeile öffnen. Bei G und N bleibt
das Archiv zu. Überlege bei ?B oder ?U, welcher Befund die Frage
offenlassen würde. Begründe den Unterschied zwischen Zeile 1 und 2.`
}

const valid = votes=>Array.isArray(votes) && votes.length===cards.length &&
  Array.from(votes).every(v=>typeof v==='string' && /^(G|N|\??[BU])$/.test(v))
function choices(line) {
  const votes=line.trim().toUpperCase().split(/\s+/)
  return valid(votes)?votes:null
}

function inspect(votes) {
  if (!valid(votes)) throw Error('Sechs gültige Kürzel fehlen')
  // Synthetic exact archive. Access only the chosen coordinate of each pair.
  const offsets=[[499,0],[499,0],[1,0],[0,0],[0,0],[0,1]]
  const precision=require('./fork-precision.js').createPrecisionReview()
  const solve=require('./fork-policy.js').createForkPolicy()
  return cards.map(([bridgeUs,bypassUs,d],i)=>{
    const report=precision({...sample,bridgeUs,bypassUs})
    const low=report.windows.map(w=>w.firstUs)
    const high=report.windows.map(w=>w.lastUs)
    const check=stamps=>solve({schema:'road-fork-policy/1',synthetic:true,idleWatts:0,
      histories:report.windows.map(({clear},j)=>({clear,receivedUs:stamps[j]+d}))})
    // An earlier receipt can always be held until its later counterpart.
    // The latest corner certifies a rectangle. Its earliest can rule it out.
    function outcome(first,last) {
      const worst=check(last)
      if (worst.policy) return 'G'
      if (!check(first).policy) return 'N'
      return '?'
    }
    const result=outcome(low,high)
    if ((result==='G')!==(d<report.firstFailure.delayUs))
      throw Error('Precision and policy disagree')
    function open(j,value) {
      if (value<low[j] || value>high[j]) throw Error('Stamp outside print window')
      const a=low.slice(), b=high.slice()
      a[j]=b[j]=value
      return outcome(a,b)
    }
    const counts=[0,1].map(j=>{
      const bins={G:0,N:0,'?':0}
      for (let value=low[j];value<=high[j];value++) bins[open(j,value)]++
      return bins
    })
    const sufficient=['B','U'].filter((_,j)=>!counts[j]['?'])
    if (result==='?' && sufficient.length===2) throw Error('Ambiguous inspection menu')
    const answer=result==='?'?sufficient[0]??'?':result
    const vote=votes[i]
    const j='BU'.indexOf(vote.at(-1))
    let reading=null
    if (j>=0) {
      const value=report.windows[j].labelUs+offsets[i][j]
      reading={key:'BU'[j],value,arrival:value+d,decision:open(j,value),
        other:'BU'[1-j],first:low[1-j]+d,last:high[1-j]+d}
    }
    const {policy,result:latestResult}=check(high)
    return {answer,correct:answer===vote[0],vote,counts,reading,
      earliest:low.map(t=>t+d),latest:high.map(t=>t+d),latestResult,
      rule:policy && {timer:policy.timeoutUs,fallback:policy.fallback==='bridge'?'B':'U'}}
  })
}

function explain(rows) {
  return rows.map(({answer,correct,vote,counts,reading,earliest,latest,latestResult,rule},i)=>{
    const reason=rule?`Bei Stille bis ${seconds(rule.timer)} s bleibt ${rule.fallback}. Die Kontrolle verlangt weiter eine Freigabe.`:
      answer==='N'?'Selbst die frühesten Eingänge liegen beide nach der Wahl.':
      latestResult==='indistinguishable'?'Eine rechtzeitige Meldung genügt. Bleiben beide bis zur Wahl aus, fehlt die Unterscheidung.':
      answer==='U'?'B meldet sich immer vor der Wahl. Entscheidend ist allein die Kontrollfrist für U.':
        'Zwei Bedingungen müssen halten. B muss bis zur Wahl eintreffen und U bis zur Kontrollfrist.'
    const lines=[`Zeile ${i+1} · Wahl ${vote} · ${correct?'richtig':'prüfe erneut'} · Lösung ${answer}`,
      ...earliest.map((t,j)=>`Eingang ${'BU'[j]} von ${seconds(t)} bis ${seconds(latest[j])} s.`),reason]
    for (const [j,c] of counts.entries())
      lines.push(`  ${'BU'[j]} öffnen · ${c.G} sicher möglich · ${c.N} unmöglich · ${c['?']} offen`)
    if (reading) {
      const {key,value,arrival,decision,other,first,last}=reading
      const label={G:'garantiert',N:'unmöglich','?':'weiter offen'}[decision]
      lines.push(`Geöffnet wurde ${key} bei ${seconds(value)} s. Eingang ${seconds(arrival)} s. Ergebnis ${label}.`)
      if (decision==='?') lines.push(
        `Beide Eingänge für ${other} wären möglich. Bei ${seconds(first)} s klappt es, bei ${seconds(last)} s scheitert es.`)
    }
    return lines.join('\n')
  }).join('\n\n')
}

module.exports={choices,inspect,explain,sheet}
async function main(args) {
  if (args.length && !(args.length===1 && args[0]==='--blatt')) {
    console.error('Bitte ohne Option oder mit --blatt starten.')
    process.exitCode=2
    return
  }
  console.log(sheet())
  if (args.length) return
  console.log('\nSechs Kürzel mit Leerzeichen abgeben. Die Eingabetaste schließt die Wahl ab.')
  const input=createInterface({input:process.stdin,crlfDelay:Infinity})
  let votes
  for await (const line of input) {
    votes=choices(line)
    break
  }
  input.close()
  if (!votes) {
    console.error('Bitte mit sechs gültigen Kürzeln neu beginnen.')
    process.exitCode=2
    return
  }
  console.log('\nDie Häufigkeiten zählen mögliche Stempelwerte, keine Wahrscheinlichkeiten.')
  console.log('Die Lösung ? lässt beide Prüfanfragen zu.\n')
  console.log(explain(inspect(votes)))
}
if (require.main===module) main(process.argv.slice(2))
