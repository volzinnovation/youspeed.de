'use strict'
// Private counterfactual at the origin. No feeds, navigation or device calls.
const fs=require('node:fs')
const {createHash}=require('node:crypto')
const {failureStudy}=require('./failures')
const {experiment}=require('./departures')
const deadline=22*3600+60
const ttl=900

function createDesk() {
  const raw=fs.readFileSync(require.resolve('./karlsruhe.js'))
  if(createHash('sha256').update(raw).digest('hex')!=='c90b0633fee6618c1629ba393d6ca18bf7669aa0f34bd4293ca4a02eacbb82d1')
    throw Error('Unexpected road extract')
  const data=JSON.parse(raw.toString().trim().replace(/^const region = /,'').replace(/;$/,''))
  const study=failureStudy(data)
  const {simulate}=experiment(data)
  const {base,alternatives}=study
  const openAdvantageB=alternatives[2].outcomes[0].arrival-alternatives[1].outcomes[0].arrival
  // For a fixed approach, later charging completion cannot improve
  // earliest arrival on FIFO roads. Find the largest whole-second queue
  // in the exercise that would still work if there were evidence for it.
  const ceilings=new Map()
  function ceiling(key,plan,fast) {
    if(!ceilings.has(key)) {
      let lo=fast.arrival<=deadline?0:-1,hi=121
      while(lo>=0&&hi-lo>1) {
        const mid=Math.floor((lo+hi)/2),trip=plan(mid)
        if(trip.status!=='modeled'||trip.inbound.sections.join()!==fast.inbound.sections.join())
          throw Error('Incomplete queue comparison')
        if(trip.arrival<=deadline) lo=mid
        else hi=mid
      }
      ceilings.set(key,lo<0?null:lo)
    }
    return ceilings.get(key)
  }
  // Use the original A3 open and closed cases. If the road report is
  // missing, exclude the disputed way on both legs even if it is open.
  function compare(road,delay,bLimit,aLimit=120) {
    if(!['open','closed','unknown'].includes(road) ||
       ![delay,bLimit,aLimit].every(n=>Number.isInteger(n)&&n>=0&&n<=120))
      throw RangeError('Check the three synthetic bounds')
    const scenario=road==='open'?0:4
    const {closures}=study.cases[scenario]

    function leave(elapsed,reply) {
      const start=base.start+elapsed
      const rows=alternatives.map(({id,stop})=>{
        const isB=id==='B'
        if(isB&&reply==='silent') return {id,reason:'missing'}
        const limit=isB?(reply==='old'?0:bLimit):id==='A'?aLimit:0
        // Both standing reports start at 21:48. The old zero-wait
        // estimate for B was already 776 s old. A reply is newly observed.
        const age=isB?(reply==='old'?776:0):elapsed
        const plan=queueSeconds=>simulate({...base,stop,closures,start,queueSeconds})
        const fast=plan(0)
        if(fast.status!=='modeled') throw Error('Incomplete road model')
        const dockAge=age+fast.inbound.seconds+stop.eachWaySeconds
        if(dockAge>ttl) return {id,age,dockAge,reason:'expired'}
        const slow=limit?plan(limit):fast
        if(slow.status!=='modeled'||fast.inbound.sections.join()!==slow.inbound.sections.join()||
           slow.arrival<fast.arrival) throw Error('No common approach')
        // One approach, then reroute at the observed departure from the
        // stop. FIFO makes the upper wait a worst case for this model.
        const margin=deadline-slow.arrival
        const maxQueue=ceiling([scenario,start,id].join('/'),plan,fast)
        if((margin>=0)!==(maxQueue!==null&&limit<=maxQueue)) throw Error('Inconsistent queue bound')
        return {id,age,dockAge,limit,maxQueue,margin,earliest:fast.arrival,latest:slow.arrival,
          reason:margin<0?'late':'alternative',approach:fast.inbound.sections,
          onward:slow.outbound.sections,changes:slow.outbound.changes,
          inboundSeconds:fast.inbound.seconds,chargeSeconds:fast.charge.seconds,
          onwardSeconds:slow.outbound.seconds}
      })
      const eligible=rows.filter(row=>row.reason==='alternative')
      const best=eligible.sort((a,b)=>a.latest-b.latest)[0]
      if(best) best.reason='selected'
      return {start,selected:best?.id??null,latest:best?.latest??null,rows}
    }
    const now=leave(0,'old')
    const answered=leave(delay,'fresh')
    const silent=leave(delay,'silent')
    const c=now.rows[2],later=silent.rows[2]
    return {synthetic:true,attribution:study.attribution,roadSha256:study.roadSha256,
      road,openAdvantageB,avoidedWays:[...closures],delay,aLimit,bLimit,deadline,ttl,now,answered,silent,
      waitCovered:!!answered.selected&&!!silent.selected,
      fallbackC:{naiveMargin:c.margin-delay,actualMargin:later.margin,
        changedPath:c.onward.join()!==later.onward.join()}}
  }
  return compare
}

function card(trial) {
  function difference(margin) {
    return Math.abs(margin).toFixed(3).replace('.',',')+' s '+(margin<0?'zu spät':'übrig')
  }
  const lines=[
    'Karlsruhe · Synthetische Ladepunkte · Keine Fahranweisung',
    'Montag 21:48 Uhr · Ziel bis 22:01 Uhr · Rückfrage bei B dauert '+trial.delay+' s.',
    'Ohne Sperrung und ohne Warteschlangen käme B bei sofortiger Abfahrt '+
      trial.openAdvantageB.toFixed(2).replace('.',',')+' s vor C an.',
    'Die bisherige Meldung für B ist 776 s alt und gibt 0 s Wartezeit an.',
    'Höchste Wartezeit bei A '+trial.aLimit+' s, bei B laut neuer Auskunft '+trial.bLimit+' s, bei C 0 s.',
    ({open:'Straße offen.',closed:'Straße gesperrt. Das Modell meidet den Abschnitt auf beiden Teilstrecken.',
      unknown:'Straßenmeldung fehlt. Das Modell meidet den Abschnitt auf beiden Teilstrecken.'})[trial.road]
  ]
  for(const [title,step] of [['Sofort',trial.now],['Mit neuer Auskunft',trial.answered],['Ohne Antwort',trial.silent]]) {
    lines.push('',title+' · '+(step.selected?'Wahl '+step.selected:'Keine fristgerechte Wahl'))
    for(const row of step.rows) {
      if(row.reason==='missing') lines.push('B · Keine neue Auskunft. Alten Wert verwerfen.')
      else if(row.reason==='expired') lines.push('B · Meldung bei Ankunft am Ladepunkt '+
        row.dockAge.toFixed(3).replace('.',',')+' s alt. Grenze 900 s überschritten.')
      else lines.push(row.id+' · '+difference(row.margin)+(row.reason==='late'?' · ausscheiden':''))
    }
  }
  const c=trial.fallbackC
  lines.push('','Nach der Rückfrage · Welche Wartezeit ließe der Termin zu?',
    ...trial.answered.rows.map(row=>row.id+' · '+(row.maxQueue===null?'Selbst ohne Warten zu spät.':
      'Höchstens '+row.maxQueue+' s.')),
    'Das sind rechnerische Grenzen, keine neuen Auskünfte.',
    '','C · Einfaches Verschieben ergäbe '+difference(c.naiveMargin)+'.',
    'Neu berechnet '+difference(c.actualMargin)+'.'+(c.changedPath?' Auch der weitere Weg ändert sich.':''),
    trial.waitCovered?'Der Termin hält im Modell auch ohne Antwort.':
      'Die Rückfrage kann den Termin kosten. Eine günstige Antwort ist nicht zugesichert.',
    'Keine Aussage über reale Zufahrten oder freie Ladepunkte.',trial.attribution)
  return lines.join('\n')
}

module.exports={createDesk,card}
if(require.main===module) {
  const [mode,...args]=process.argv.slice(2)
  try {
    const compare=createDesk()
    if(mode==='--probe'&&[3,4].includes(args.length)) {
      const [road,...numbers]=args
      if(!numbers.every(s=>/^(0|[1-9]\d*)$/.test(s))) throw RangeError('Integer seconds only')
      console.log(card(compare(({offen:'open',gesperrt:'closed',unklar:'unknown'})[road],...numbers.map(Number))))
    } else if(!args.length&&['--bericht','--json'].includes(mode)) {
      const cases=[['open',23,59],['open',23,60],['open',24,59],['open',24,60],
        ['open',24,60,33],['unknown',2,0]].map(args=>compare(...args))
      console.log(mode==='--json'?JSON.stringify(cases):cases.map(card).join('\n\n'))
    } else throw RangeError('Check arguments')
  } catch {
    console.error('Keine Zusage. Szenario, Straßenmodell und Sekundenwerte prüfen.')
    process.exitCode=2
  }
}
