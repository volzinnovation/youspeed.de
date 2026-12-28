'use strict'
// Post-commitment only. A second permission check occurs at dock entry.
// No interruption in this exercise is observable at the last waiting place.
const { readFileSync } = require('node:fs')
const { createReview } = require('./fork-provider.js')
const schema = 'road-fork-dock/1'
const shape = (o,keys)=>o && typeof o==='object' && !Array.isArray(o) &&
  Object.keys(o).length===keys.length && keys.every(k=>Object.hasOwn(o,k))
const time = (t,after)=>Number.isSafeInteger(t) && t>after && t<86400e6

function validate(input,lastGateUs) {
  function history(h) {
    return h===null || shape(h,['lostUs','restoredUs']) && time(h.lostUs,lastGateUs) &&
      (h.restoredUs===null || time(h.restoredUs,h.lostUs))
  }
  if (!shape(input,['schema','synthetic','branch','histories']) ||
      input.schema!==schema || input.synthetic!==true ||
      !Array.isArray(input.histories) || !input.histories.length || input.histories.length>64 ||
      !Array.from(input.histories).every(history))
    throw RangeError('Expected 1–64 synthetic histories with interruptions after the last gate time')
}

// The blocked intervals are inclusive integer gate ticks. At the earliest
// uncovered tick take the covering interval that extends furthest. Replacing
// any other interval covering that tick never shortens the covered prefix.
function compare(first,last,blocked) {
  const witness=[]
  const windows=[]
  let cursor=first
  while (cursor<=last) {
    let best=null, next=last+1
    for (const gap of blocked) {
      if (gap.firstUs>cursor) next=Math.min(next,gap.firstUs)
      else if (gap.lastUs>=cursor && (!best || gap.lastUs>best.lastUs)) best=gap
    }
    if (best) {
      witness.push(best.index)
      cursor=best.lastUs+1
    } else {
      windows.push({firstUs:cursor,lastUs:next-1})
      cursor=next
    }
  }
  const count=windows.reduce((sum,w)=>sum+w.lastUs-w.firstUs+1,0)
  return {count,windows,witness:count?[]:witness}
}

function createDockReview() {
  const earlier=structuredClone(require('./fork-provider.json'))
  // Move just the clearance to the original bridge bulletin time.
  earlier.clearance.receivedUs=earlier.bridgeUs
  const road=createReview()(earlier)
  if (earlier.idleWatts!==0 || road.result!=='certified')
    throw Error('Expected the fixed zero-draw fork commitment')
  return function review(input) {
    const run=road.policy.runs.find(r=>r.clear===input?.branch)
    if (!run) throw RangeError('Expected a committed branch')
    const first=run.passedUs
    const last=first+run.slackUs
    const deadlineUs=run.dockUs+run.slackUs
    const travelUs=run.dockUs-first
    validate(input,last)
    const blocked=[]
    const individual=input.histories.map((h,index)=>{
      // With the directed prefix fixed, a later gate release shifts dock
      // arrival one for one. The replacement counts at its own arrival.
      if (h===null) return {count:last-first+1,firstUs:first}
      const badStart=Math.max(first,h.lostUs-travelUs)
      const badEnd=Math.min(last,(h.restoredUs??(deadlineUs+1))-1-travelUs)
      if (badStart<=badEnd) blocked.push({index,firstUs:badStart,lastUs:badEnd})
      const count=last-first+1-Math.max(0,badEnd-badStart+1)
      const now=badStart>first || badEnd<first
      return {count,firstUs:count?(now?first:badEnd+1):null}
    })
    const common=compare(first,last,blocked)
    const release=common.windows[0]?.firstUs
    const plan=common.count?{gateUs:release,extraHoldUs:release-first,
      dockUs:run.dockUs+(release-first)}:null
    const result=plan?'common-release':common.witness.length===1?'unavoidable-refusal':'no-common-release'
    return {schema,synthetic:true,branch:run.clear,committedUs:run.departedUs,
      firstGateUs:first,lastGateUs:last,firstDockUs:run.dockUs,deadlineUs,
      remainingMilliWh:run.remainingMilliWh,individual,common,result,plan}
  }
}

function explain(review,sample) {
  const base=review(sample)
  const changed=structuredClone(sample)
  changed.histories[1].restoredUs--
  const one=review(changed)
  if (base.result!=='no-common-release' || base.common.witness.length!==3 || one.common.count!==1)
    throw Error('Geändertes Rechenbeispiel')
  const s=t=>(t/1e6).toFixed(6).replace('.',',')
  return `Ost · Synthetisches Planspiel · Keine Fahranweisung
Bei ${s(base.committedUs)} s ist die Wahl für den Umweg gefallen.
Die Gabelung ist vorbei. Nur am Prüfpunkt bleibt im Modell Zeit zum Warten.
Von ${s(base.firstGateUs)} bis ${s(base.lastGateUs)} s sind es ${base.lastGateUs-base.firstGateUs+1} mögliche Zeitpunkte.

Erst danach kann die Freigabe für die Auswertung zu Ost ausfallen.
Für jeden der drei möglichen Abläufe bleiben einzeln genügend Zeiten übrig.
Auch für je zwei Abläufe gibt es eine gemeinsame Zeit.
Für alle drei zusammen bleibt keine. Ohne weitere Belege bleibt die Zusage aus.

Kommt die Ersatzfreigabe im zweiten Fall 1 µs früher, passt genau eine Zeit.
Nach ${one.plan.extraHoldUs} µs zusätzlicher Wartezeit endet der Halt bei ${s(one.plan.gateUs)} s.
Der Modelllauf erreicht Ost bei ${s(one.plan.dockUs)} s.
Diese Regel setzt voraus, dass die möglichen Abläufe vorher bekannt sind.`
}

module.exports={createDockReview}
if (require.main===module) {
  const args=process.argv.slice(2)
  if (args.length && (args.length!==1 || !['--stdin','--bericht'].includes(args[0]))) {
    console.error('Bitte ohne Option, mit --bericht oder mit --stdin starten.')
    process.exitCode=2
  } else {
    const review=createDockReview()
    const sample=args[0]==='--stdin'?JSON.parse(readFileSync(0,'utf8')):require('./fork-dock.json')
    console.log(args[0]==='--bericht'?explain(review,sample):JSON.stringify(review(sample),null,2))
  }
}
