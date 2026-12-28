'use strict'
// Two fictional vehicles. A shorter charge may start first only if that
// vehicle is already waiting when the connector becomes available.
const fs=require('node:fs')
const {createDesk}=require('./queue-call')
const {failureStudy}=require('./failures')
const {experiment}=require('./departures')

const policies=['fifo','short','unknown','upperOnly']
const replies={none:[false,false],first:[true,false],second:[false,true],both:[true,true]}
const sum=world=>world.arrival[0]+world.arrival[1]

// For each possible order keep its latest feasible integer backlog.
// A larger backlog need not preserve the order. The upperOnly column
// deliberately ignores that problem under shortest-service priority.
function endpoints(gap,limit) {
  const rows=[]
  function add(first,q,rules) {
    rows.push({first,queue:[q,q],rules})
  }
  if(Math.abs(gap)>limit) {
    add(gap>0?1:2,limit,policies.slice())
  } else {
    if(gap>0) add(1,gap-1,['short'])
    add(1,limit,gap>=0?['fifo','unknown']:['unknown'])
    add(2,limit,gap<=0?policies.slice():['short','unknown','upperOnly'])
  }
  return rows
}

function choices(options,heard,protect={}) {
  const result={}
  for(const policy of policies) {
    let choice=null,lowest=Infinity
    for(const [pair,option] of Object.entries(options)) {
      if([...pair].some((id,i)=>id==='B'&&!heard[i])) continue
      const rows=option.worlds.filter(w=>w.rules.includes(policy))
      if(!rows.length) throw Error('Missing service order')
      if(!rows.every(w=>w.covered)) continue
      if(protect[policy]&&rows.some(w=>w.arrival.some((a,i)=>a>protect[policy][i]))) continue
      const worst=Math.max(...rows.map(sum))
      if(worst<lowest) { choice=pair; lowest=worst }
    }
    result[policy]=choice
  }
  return result
}

function decisions(now,later,cases) {
  function worst(options,pair,policy) {
    if(pair===null) return null
    const rows=options[pair].worlds.filter(w=>w.rules.includes(policy))
    // The total uses a single feasible order. Personal maxima may occur
    // under different orders, so do not sum them to estimate joint cost.
    return {total:Math.max(...rows.map(sum)),
      personal:[0,1].map(i=>Math.max(...rows.map(w=>w.arrival[i])))}
  }
  const limits={}
  for(const policy of policies) limits[policy]=worst(now,cases.now[policy],policy)?.personal
  const guarded={}
  for(const [key,heard] of Object.entries(replies)) guarded[key]=choices(later,heard,limits)
  const result={}
  for(const policy of policies) {
    const leave=worst(now,cases.now[policy],policy)?.total??null
    result[policy]={}
    for(const [name,events] of Object.entries({uncertain:Object.keys(replies),one:['first','second'],both:['both']})) {
      const after=events.map(event=>worst(later,cases[event][policy],policy))
      const wait=after.includes(null)?null:Math.max(...after.map(r=>r.total))
      const choice=wait!==null&&(leave===null||wait<leave)?'wait':leave===null?null:'now'
      let protection=null
      if(leave!==null&&wait!==null) {
        const personal=limits[policy]
        const change=personal.map((old,i)=>Math.max(...after.map(r=>r.personal[i]))-old)
        const plans=events.map(event=>guarded[event][policy])
        const safe=plans.includes(null)?null:Math.max(...plans.map(pair=>worst(later,pair,policy).total))
        protection={personal,change,plans,safe,choice:safe!==null&&safe<leave?'wait':'now'}
      }
      result[policy][name]={events,leave,wait,choice,protection}
    }
  }
  return result
}

function createStagger() {
  const desk=createDesk() // verifies the frozen extract and the original observations
  const data=JSON.parse(fs.readFileSync(require.resolve('./karlsruhe.js'),'utf8')
    .trim().replace(/^const region = /,'').replace(/;$/,''))
  const {base,alternatives}=failureStudy(data)
  const {simulate}=experiment(data)
  const initial=[30,39]
  return function stagger(args) {
    const {road,delay,gap,bLimit,aLimit=120,firstDue,secondDue,onlyB=false}=args
    if(Object.keys(args).some(k=>!['road','delay','gap','bLimit','aLimit','firstDue','secondDue','onlyB'].includes(k))||
       !Number.isInteger(gap)||Math.abs(gap)>120||typeof onlyB!=='boolean'||
       ![firstDue,secondDue].every(x=>Number.isInteger(x)&&x>=0&&x<=900))
      throw RangeError('Check both deadlines, stagger and outage')
    const deadlines=[firstDue,secondDue].map(x=>22*3600+x)
    const offset=[Math.max(0,-gap),Math.max(0,gap)]
    const t=desk(road,delay,bLimit,aLimit)
    if(t.now.rows[1].reason!=='expired'||t.silent.rows[1].reason!=='missing')
      throw Error('Unexpected B observation')

    function stage(step) {
      const sites={},options={}
      for(const row of step.rows) {
        const {id,limit}=row
        if(row.reason==='expired'||(onlyB&&id!=='B')) continue
        const {stop}=alternatives.find(a=>a.id===id)
        const cars=offset.map((shift,i)=>{
          const start=step.start+shift
          const plan={...base,start,stop,closures:t.avoidedWays,initialKWh:initial[i]}
          const cache=new Map()
          function finish(wait) {
            if(!cache.has(wait)) {
              const trip=simulate({...plan,queueSeconds:wait})
              if(trip.status!=='modeled'||trip.inbound.sections.join()!==row.approach.join()||
                 trip.inbound.seconds!==row.inboundSeconds||trip.wait!==wait)
                throw Error('No common fixed approach')
              cache.set(wait,trip)
            }
            return cache.get(wait)
          }
          const age=row.dockAge+shift
          if(age>t.ttl) throw Error('Stale stop evidence')
          const dock=start+row.inboundSeconds+stop.eachWaySeconds
          return {start,dock,age,service:finish(0).charge.seconds,finish}
        })
        if(!(cars[0].service>cars[1].service&&cars[1].service>0))
          throw Error('Unexpected charging order')
        sites[id]={limit,cars,approach:row.approach}
      }
      for(const [a,x] of Object.entries(sites)) for(const [b,y] of Object.entries(sites)) {
        const cars=[x.cars[0],y.cars[1]]
        const bounds=a===b?endpoints(gap,x.limit):
          [{first:null,queue:[x.limit,y.limit],rules:policies.slice()}]
        const worlds=bounds.map(({first,queue,rules})=>{
          // One block of work at each site, measured from the first dock
          // there. Access and onward driving never occupy the plug.
          const waits=queue.slice()
          if(first!==null) {
            const i=first-1,j=1-i
            waits[i]=queue[i]-offset[i]
            waits[j]=Math.max(0,queue[j]+cars[i].service-offset[j])
          }
          const started=cars.map((car,i)=>car.dock+waits[i])
          const released=cars.map((car,i)=>started[i]+car.service)
          const rides=cars.map((car,i)=>car.finish(waits[i]))
          const arrival=rides.map(r=>r.arrival)
          const margin=arrival.map((a,i)=>deadlines[i]-a)
          return {first,queue,rules,started,released,arrival,margin,covered:margin.every(m=>m>=0),
            exits:rides.map(r=>r.outbound.sections)}
        })
        options[a+b]={approaches:[x.approach,y.approach],docks:cars.map(c=>c.dock),
          ageAtDock:cars.map(c=>c.age),service:cars.map(c=>c.service),worlds}
      }
      return options
    }

    const now=stage(t.now),later=stage(t.answered)
    if(!later.BB) throw Error('Missing fresh report')
    const cases={now:choices(now,replies.none)}
    for(const [key,heard] of Object.entries(replies)) cases[key]=choices(later,heard)
    return {synthetic:true,scope:'Different charges, integer external workloads. No reservation or navigation.',
      attribution:t.attribution,roadSha256:t.roadSha256,road,delay,gap,aLimit,bLimit,onlyB,deadlines,
      initialKWh:initial.slice(),targetKWh:base.targetKWh,offset,ttl:t.ttl,excludedB:{now:'expired',silent:'missing'},
      now,later,cases,decisions:decisions(now,later,cases)}
  }
}

function card(t) {
  const seconds=x=>x.toFixed(3).replace('.',',')+' s'
  const time=x=>new Date(x*1000).toISOString().slice(11,19)
  const lines=[
    'Karlsruhe · Synthetisches Beispiel ab 21:48 Uhr · Keine Fahranweisung',
    ({open:'Straße offen',closed:'Straße gesperrt',unknown:'Meldung fehlt, Umweg berücksichtigt'})[t.road]+
      ' · Termine '+t.deadlines.map(time).join(' und ')+'.',
    'Fahrt 1 startet mit 30 kWh, Fahrt 2 mit 39 kWh. Beide laden bis 48 kWh.',
    'Startversatz '+t.offset.join(' / ')+' s. Rückfrage vor beiden Starts '+t.delay+' s.',
    (t.onlyB?'A und C ausgefallen.':'A bis '+t.aLimit+' s, C ohne Rückstau.')+
      ' B bis '+t.bLimit+' s Rückstau ab erster Ankunft, eine neue Auskunft je Fahrt erforderlich.',
    'BC bedeutet Fahrt 1 zu B, Fahrt 2 zu C. – bedeutet keine fristgerechte Wahl.',
    'Antwort · Ankunftsfolge · Kürzere Ladung unter Wartenden zuerst · Vorrang unbekannt'
  ]
  for(const [key,title] of [['now','Sofort'],['none','Keine Antwort'],['first','Nur Fahrt 1'],
    ['second','Nur Fahrt 2'],['both','Beide Antworten']]) {
    const row=t.cases[key]
    lines.push([title,...[row.fifo,row.short,row.unknown].map(a=>a??'–')].join(' · '))
  }
  lines.push('','Beide nach B · kürzere Ladung unter Wartenden zuerst.',
    'Mögliche Reihenfolgen mit jeweils größtem Rückstau. Minus bedeutet Verspätung.')
  for(const w of t.later.BB.worlds.filter(w=>w.rules.includes('short')))
    lines.push(w.queue[0]+' s Rückstau · Fahrt '+w.first+' zuerst · Restzeit 1 / 2 '+w.margin.map(seconds).join(' / '))
  if(t.cases.both.short!==t.cases.both.upperOnly)
    lines.push('Nur mit dem Höchstwert gerechnet ergäbe sich '+(t.cases.both.upperOnly??'–')+
      '. Für die Entscheidung zählen alle zulässigen Wartezeiten.')
  lines.push('','Vor der Rückfrage bei unbekanntem Vorrang')
  for(const [key,label] of [['uncertain','Keine Antwort gesichert'],['one','Genau eine Antwort'],
    ['both','Beide Antworten gesichert']]) {
    const how=t.decisions.unknown[key].choice
    lines.push(label+' · '+(how===null?'Keine Zusage':how==='now'?'Sofort im Modell':'Rückfrage im Modell'))
  }
  const guard=t.decisions.unknown.both.protection
  if(guard) {
    lines.push('','Bei zwei sicheren Antworten · Rückfrage im Vergleich zur sofortigen Abfahrt.',
      'Änderung der spätesten Ankunft je Fahrt. Plus bedeutet später.',
      guard.change.map(s=>(s>=0?'+':'')+seconds(s)).join(' / '),
      'Darf sich keine der beiden Obergrenzen verschlechtern? Dann '+
      (guard.choice==='wait'?'Rückfrage und '+guard.plans[0]+'.':'sofort im Modell starten.'))
  }
  lines.push('Keine Buchung, keine Aussage über reale Verfügbarkeit oder Zustellung.',t.attribution)
  return lines.join('\n')
}

module.exports={createStagger,card}
if(require.main===module) {
  const [mode,...args]=process.argv.slice(2)
  try {
    const run=createStagger()
    if(!args.length&&['--bericht','--json'].includes(mode)) {
      const cases=[[6,229,60,true],[6,229,228,true],[-6,229,60,true],[-7,229,60,true],
        [6,59,60,false],[6,59,60,false,33]].map(([gap,firstDue,secondDue,onlyB,aLimit])=>
        run({road:'open',delay:23,gap,bLimit:6,aLimit,firstDue,secondDue,onlyB}))
      console.log(mode==='--json'?JSON.stringify(cases):cases.map(card).join('\n\n'))
    } else {
      const [word,...nums]=args
      const onlyB=mode==='--nur-b'
      if(!(onlyB?nums.length===5:mode==='--probe'&&[5,6].includes(nums.length))||
         !nums.every((n,i)=>(i===1?/^(0|-?[1-9]\d*)$/:/^(0|[1-9]\d*)$/).test(n)))
        throw RangeError('Check arguments')
      const road=({offen:'open',gesperrt:'closed',unklar:'unknown'})[word]
      const [delay,gap,bLimit,firstDue,secondDue,aLimit]=nums.map(Number)
      console.log(card(run({road,delay,gap,bLimit,firstDue,secondDue,aLimit,onlyB})))
    }
  } catch {
    console.error('Keine Zusage. Startzeiten, Fristen, Vorrang und Straßenlage prüfen.')
    process.exitCode=2
  }
}
