'use strict'
// One fictional connector per site. Both vehicles leave together.
// The external queue clears once. A car releases the plug before driving out.
const fs=require('node:fs')
const {createDesk}=require('./queue-call')
const {failureStudy}=require('./failures')
const {experiment}=require('./departures')

function score(arrival,deadlines) {
  const margin=arrival.map((a,i)=>deadlines[i]-a)
  return {arrival,margin,covered:margin.every(x=>x>=0)}
}

const totalArrival=r=>r.arrival[0]+r.arrival[1]

function assignments(stops,reports,deadlines) {
  const options={}
  for(const a of Object.keys(stops)) for(const b of Object.keys(stops)) {
    if((a==='B'&&!reports[0])||(b==='B'&&!reports[1])) continue
    const x=stops[a],y=stops[b],same=a===b
    const separate=score([x.alone,y.alone],deadlines)
    const first=score([x.alone,same?y.behind:y.alone],deadlines)
    const second=score([same?x.behind:x.alone,y.alone],deadlines)
    // Keep each order intact. No single outcome puts both drivers second.
    options[a+b]={separate,first,second,bothOrders:first.covered&&second.covered,
      worstTotal:Math.max(totalArrival(first),totalArrival(second))}
  }
  function best(key) {
    let choice=null,lowest=Infinity
    for(const [name,row] of Object.entries(options)) {
      if(!(key?row[key].covered:row.bothOrders)) continue
      const value=key?totalArrival(row[key]):row.worstTotal
      if(value<lowest) { choice=name; lowest=value }
    }
    return choice
  }
  return {reports,independent:best('separate'),ifFirst:best('first'),
    ifSecond:best('second'),shared:best(null),options}
}

// Compare the worst sums of upper arrivals. The pair may split after
// seeing who received an answer but before it knows the service order.
function decision(cases,events) {
  const total=c=>c.shared===null?null:c.options[c.shared].worstTotal
  const now=total(cases.now),outcomes=events.map(e=>total(cases[e]))
  const wait=outcomes.includes(null)?null:Math.max(...outcomes)
  return {events,now,wait,choice:now===null?(wait===null?null:'wait'):
    wait!==null&&wait<now?'wait':'now'}
}

function createShared() {
  const desk=createDesk() // pins the frozen extract and rechecks dock age
  const data=JSON.parse(fs.readFileSync(require.resolve('./karlsruhe.js'),'utf8')
    .trim().replace(/^const region = /,'').replace(/;$/,''))
  const {base,alternatives}=failureStudy(data)
  const {simulate}=experiment(data)

  return function shared(road,delay,bLimit,firstDue,secondDue,aLimit=120,onlyB=false) {
    if(typeof onlyB!=='boolean') throw RangeError('Check site outage')
    if(![firstDue,secondDue].every(x=>Number.isInteger(x)&&x>=0&&x<=900))
      throw RangeError('Check both deadlines after 22:00')
    const deadlines=[firstDue,secondDue].map(x=>22*3600+x)
    const t=desk(road,delay,bLimit,aLimit)
    function stations(step) {
      const result={}
      for(const row of step.rows) {
        if((onlyB&&row.id!=='B')||row.reason==='expired'||row.reason==='missing') continue
        const {stop}=alternatives.find(x=>x.id===row.id)
        const wait=row.limit+row.chargeSeconds
        const next=simulate({...base,stop,closures:t.avoidedWays,start:step.start,queueSeconds:wait})
        if(next.status!=='modeled'||next.wait!==wait||!(next.charge.seconds>0)||
           next.charge.seconds!==row.chargeSeconds||next.inbound.sections.join()!==row.approach.join()||
           !(row.dockAge<=t.ttl&&next.arrival>=row.latest)) throw Error('Cannot replay shared stop')
        result[row.id]={ageAtDock:row.dockAge,externalQueue:row.limit,service:row.chargeSeconds,
          alone:row.latest,behind:next.arrival,aloneExit:row.onward,behindExit:next.outbound.sections}
      }
      return result
    }
    const now=stations(t.now),later=stations(t.answered)
    if(t.now.rows[1].reason!=='expired'||t.silent.rows[1].reason!=='missing'||!later.B)
      throw Error('Unexpected B observation')
    const cases={now:assignments(now,[false,false],deadlines)}
    for(const [name,mask] of Object.entries({none:0,first:1,second:2,both:3}))
      cases[name]=assignments(later,[!!(mask&1),!!(mask&2)],deadlines)
    return {synthetic:true,scope:'Simultaneous model departures, one plug per site. No live evidence or navigation.',
      attribution:t.attribution,roadSha256:t.roadSha256,road,delay,aLimit,bLimit,deadlines,onlyB,
      excludedB:{now:'expired',silent:'missing'},now,later,cases,
      decisions:{uncertain:decision(cases,['none','first','second','both']),
        one:decision(cases,['first','second']),both:decision(cases,['both'])}}
  }
}

function card(t) {
  const seconds=x=>x.toFixed(3).replace('.',',')+' s'
  const time=x=>new Date(x*1000).toISOString().slice(11,19)
  const lines=[
    'Karlsruhe · Zwei Modellfahrten ab 21:48 Uhr · Keine Fahranweisung',
    ({open:'Straße offen',closed:'Straße gesperrt',unknown:'Meldung fehlt, Umweg berücksichtigt'})[t.road]+
      ' · Termine '+t.deadlines.map(time).join(' und ')+'.',
    'Rückfrage '+t.delay+' s. '+(t.onlyB?'A und C ausgefallen. Bei B höchstens '+t.bLimit+' s externe Wartezeit.':
      'Höchste externe Wartezeiten A '+t.aLimit+' s, B '+t.bLimit+' s, C 0 s.'),
    'Die alte Auskunft für B verfällt vor Ankunft. Jede Fahrt braucht ihre eigene neue Auskunft für B.',
    'Beide starten gemeinsam. BC bedeutet Fahrt 1 zu B, Fahrt 2 zu C. – bedeutet keine fristgerechte Wahl.',
    'Auskunft · getrennte Anschlüsse · ein Anschluss je Ort, Reihenfolge unbekannt'
  ]
  for(const [key,title] of [['now','Sofort'],['none','Keine Antwort'],['first','Nur Fahrt 1'],
    ['second','Nur Fahrt 2'],['both','Beide Antworten']]) {
    const row=t.cases[key]
    lines.push([title,row.independent??'–',row.shared??'–'].join(' · '))
  }
  const both=t.cases.both.options.BB
  lines.push('','Beide nach B · Zusätzliche Belegung durch die erste Ladung '+seconds(t.later.B.service)+'.',
    'Restzeit bei spätester Ankunft für Fahrt 1 und 2. Minus bedeutet Verspätung.')
  for(const [k,title] of [['first','Fahrt 1 zuerst'],['second','Fahrt 2 zuerst']])
    lines.push(title+' · '+both[k].margin.map(seconds).join(' / '))
  lines.push(both.bothOrders?'Beide Reihenfolgen halten die Termine.':
    both.first.covered?'Nur Fahrt 1 zuerst hält beide Termine.':
    both.second.covered?'Nur Fahrt 2 zuerst hält beide Termine.':'Keine Reihenfolge hält beide Termine.')
  if(t.now.C) {
    const c=t.now.C
    lines.push('','Sofort beide nach C · Ladung '+seconds(c.service)+'. Die zweite Fahrt erreicht das Ziel '+
      seconds(c.behind-c.alone)+' später als die erste.')
  }
  lines.push('','Vor der Rückfrage · Beide Termine einhalten, dann die Summe der spätesten Ankünfte minimieren.')
  for(const [key,title] of [['uncertain','Keine Antwort gesichert'],['one','Genau eine Antwort'],
    ['both','Beide Antworten gesichert']]) {
    const choice=t.decisions[key].choice
    lines.push(title+' · '+(choice===null?'Keine Zusage':
      choice==='now'?'Sofortige Abfahrt im Modell':'Gemeinsame Wartezeit im Modell'))
  }
  lines.push('Erfundene Anschlüsse und Wartezeiten. Kein Beleg für Zustellung oder Verfügbarkeit.',
    t.attribution)
  return lines.join('\n')
}

module.exports={createShared,card}
if(require.main===module) {
  const [mode,...args]=process.argv.slice(2)
  try {
    const compare=createShared()
    if(!args.length&&['--bericht','--json'].includes(mode)) {
      const rows=[[22,6,59,60],[23,6,59,60],[24,6,59,60],[23,6,59,60,33],
        [23,6,59,444,120,true],[23,6,59,445,120,true],[23,6,445,445,120,true]].map(a=>compare('open',...a))
      console.log(mode==='--json'?JSON.stringify(rows):rows.map(card).join('\n\n'))
    } else {
      const [word,...numbers]=args
      const onlyB=mode==='--nur-b'
      if(!(onlyB?numbers.length===4:mode==='--probe'&&[4,5].includes(numbers.length))||
        !numbers.every(s=>/^(0|[1-9]\d*)$/.test(s))) throw RangeError('Check arguments')
      const road=({offen:'open',gesperrt:'closed',unklar:'unknown'})[word]
      const values=numbers.map(Number)
      if(onlyB) values.push(120,true)
      console.log(card(compare(road,...values)))
    }
  } catch {
    console.error('Keine Zusage. Straßenlage, Wartezeiten und beide Termine prüfen.')
    process.exitCode=2
  }
}
