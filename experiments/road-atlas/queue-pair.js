'use strict'
// Two independent fictional journeys. No pooling of reports or queue positions.
const {createDesk}=require('./queue-call')
const hour=22*3600
const scope='Synthetic queue bounds in seconds. Two separate journeys, no joint traffic, actual service or navigation.'
const replies={none:[false,false],first:[true,false],second:[false,true],both:[true,true]}
const actions=['SS','SW','WS','WW'] // S = sofort, W = warten
const evidence={uncertain:Object.keys(replies),one:['first','second'],
  first:['first'],second:['second'],both:['both']}

function caller(trial,due) {
  const deadline=hour+due
  // The desk's selected flag and queue ceiling refer to 22:01 only.
  // Re-evaluate the measured trips, including late arrivals, never stale B.
  function choose(step) {
    const rows=step.rows.map(row=>{
      if(row.reason==='expired'||row.reason==='missing') return {id:row.id,reason:row.reason}
      if(![row.latest,row.earliest,row.dockAge].every(Number.isFinite)||
        row.earliest>row.latest||row.dockAge>trial.ttl) throw Error('Incomplete arrival evidence')
      return {id:row.id,earliest:row.earliest,latest:row.latest,reason:row.latest<=deadline?'alternative':'late'}
    })
    const best=rows.filter(r=>Number.isFinite(r.latest)).sort((a,b)=>a.latest-b.latest)[0]
    if(!best) throw Error('No current observations')
    const margin=deadline-best.latest
    if(margin>=0) best.reason='selected'
    // Keep an infeasible bound for comparison, never as a recommendation.
    return {start:step.start,fastestBound:best.id,selected:margin>=0?best.id:null,
      earliest:best.earliest,latest:best.latest,margin,rows}
  }
  return {deadline,now:choose(trial.now),answered:choose(trial.answered),silent:choose(trial.silent)}
}

function evaluate(callers,action,reply) {
  // A fresh answer belongs to its original recipient even if that
  // caller has already departed. It cannot be reassigned to the other.
  const phases=callers.map((_,i)=>action[i]==='S'?'now':replies[reply][i]?'answered':'silent')
  const trips=callers.map((c,i)=>c[phases[i]])
  const boundGains=trips.map((t,i)=>callers[i].now.latest-t.latest)
  // Different departures may encounter different queues within their
  // bounds. Compare to the earliest immediate trip. An unchanged trip
  // at the very same time has the same realization in both alternatives.
  const gains=trips.map((trip,i)=>{
    const baseline=callers[i].now
    return baseline.start===trip.start && baseline.fastestBound===trip.fastestBound?
      0:baseline.earliest-trip.latest
  })
  return {phases,gains,totalGain:gains[0]+gains[1],boundGains,
    totalBoundGain:boundGains[0]+boundGains[1],margins:trips.map(t=>t.margin)}
}

function compare(policy,events) {
  const options=actions.map(action=>{
    const possible=events.map(e=>policy[action][e])
    const lower=key=>[0,1].map(i=>Math.min(...possible.map(p=>p[key][i])))
    const minMargin=lower('margins'),minGain=lower('gains')
    // Take the minimum joint gain over real pairs. The two individual
    // worst cases need not correspond to the same reply assignment.
    return {action,minMargin,minGain,minTotalGain:Math.min(...possible.map(p=>p.totalGain)),
      minTotalBoundGain:Math.min(...possible.map(p=>p.totalBoundGain)),
      covered:minMargin.every(x=>x>=0),noLater:minGain.every(x=>x>=0)}
  })
  const eligible=options.filter(p=>p.covered).sort((a,b)=>b.minTotalGain-a.minTotalGain)
  return {options,bestTotal:eligible[0]?.action??null,
    bestNoLater:eligible.find(p=>p.noLater)?.action??null}
}

function createPair() {
  const desk=createDesk()
  return function pair(road,delay,bLimit,firstDue,secondDue,aLimit=120) {
    if(![firstDue,secondDue].every(x=>Number.isInteger(x)&&x>=0&&x<=120))
      throw RangeError('Deadlines are whole seconds after 22:00')
    const trial=desk(road,delay,bLimit,aLimit)
    const callers=[firstDue,secondDue].map(due=>caller(trial,due))
    const outcomes=Object.fromEntries(actions.map(a=>[a,Object.fromEntries(
      Object.keys(replies).map(e=>[e,evaluate(callers,a,e)]))]))
    const scenarios=Object.fromEntries(Object.entries(evidence).map(([name,events])=>
      [name,compare(outcomes,events)]))
    return {synthetic:true,scope,attribution:trial.attribution,roadSha256:trial.roadSha256,
      road,delay,aLimit,bLimit,callers,outcomes,scenarios}
  }
}

// For exactly one fresh report, find every whole-second delay window
// by replay. No interpolation across the speed transition.
function windows(road,bLimit,firstDue,secondDue,aLimit=120) {
  const pair=createPair()
  const rows=Array.from({length:121},(_,d)=>pair(road,d,bLimit,firstDue,secondDue,aLimit))
  const waits=rows.map(t=>t.scenarios.one.options.find(o=>o.action==='WW'))
  function ranges(keep) {
    const result=[]
    waits.forEach((value,i)=>{
      if(!keep(value)) return
      const last=result.at(-1)
      if(last&&last[1]===i-1) last[1]=i
      else result.push([i,i])
    })
    return result
  }
  return {synthetic:true,scope,attribution:rows[0].attribution,road,bLimit,firstDue,secondDue,aLimit,
    oneFreshBothWait:{firstOnTime:ranges(p=>p.minMargin[0]>=0),secondOnTime:ranges(p=>p.minMargin[1]>=0),
      sumEarlier:ranges(p=>p.minTotalGain>0),bothOnTimeAndSumEarlier:ranges(p=>p.covered&&p.minTotalGain>0),
      bothOnTimeAndNeitherLater:ranges(p=>p.covered&&p.noLater)}}
}

function card(t) {
  const secs=x=>x.toFixed(3).replace('.',',')+' s'
  const stamp=t=>new Date(t*1000).toISOString().slice(11,19)
  const lines=[
    'Karlsruhe · Zwei unabhängige Modellfahrten · Keine Fahranweisung',
    ({open:'Straße offen',closed:'Straße gesperrt',unknown:'Meldung fehlt, Umweg berücksichtigt'})[t.road]+
      ' · Rückfrage '+t.delay+' s · Wartegrenzen bei A '+t.aLimit+' s, bei B '+t.bLimit+' s und bei C 0 s.',
    'Die alte Auskunft für B verfällt vor Ankunft. Die neue gilt nur für die zugeordnete Fahrt.',
    'Verbleibende Zeit bei spätester Ankunft im Modell. Minus bedeutet Verspätung.'
  ]
  function entry(phase) {
    return (phase.selected??'selbst '+phase.fastestBound+' zu spät')+' ('+secs(phase.margin)+')'
  }
  t.callers.forEach((c,i)=>lines.push('Fahrt '+(i+1)+' · Termin '+stamp(c.deadline)+
    ' · sofort '+entry(c.now)+' · mit Antwort '+entry(c.answered)+' · ohne Antwort '+entry(c.silent)))
  const w=t.scenarios.one.options.find(p=>p.action==='WW')
  lines.push('','Beide warten, genau eine frische Antwort. Zeitgewinn gegenüber sofortiger Abfahrt.',
    'Vergleich der spätesten Ankünfte · '+secs(w.minTotalBoundGain)+'.',
    'Ungünstigste Zeitbilanz bei wechselnden Warteschlangen · '+secs(w.minTotalGain)+'.',
    w.covered?'Beide Termine halten im Modell.':'Mindestens ein Termin ist gefährdet.',
    'S = sofort abfahren, W = warten. Erst Fahrt 1, dann Fahrt 2.',
    'Beste gemeinsame Zeitbilanz unter Einhaltung beider Termine im Modell.')
  for(const [name,title] of [['uncertain','Keine Antwort gesichert'],['one','Genau eine, Zuordnung offen'],
    ['first','Nur Fahrt 1 erhält eine Antwort'],['second','Nur Fahrt 2 erhält eine Antwort'],
    ['both','Beide erhalten eine Antwort']]) {
    const s=t.scenarios[name]
    lines.push(title+' · '+(s.bestTotal??'keine Wahl')+' · ohne spätere Einzelfahrt '+(s.bestNoLater??'keine Wahl'))
  }
  lines.push('Keine echte Auskunft oder geprüfte Zufahrt. '+t.attribution)
  return lines.join('\n')
}

module.exports={createPair,windows,card}
if(require.main===module) {
  const [mode,...args]=process.argv.slice(2)
  try {
    if(!args.length&&['--bericht','--json'].includes(mode)) {
      const pair=createPair()
      const rows=[['open',22,6,59,60],['open',23,6,59,60],['open',23,6,59,60,33],
        ['open',23,6,59,60,34],['open',23,6,59,60,29],['open',24,0,61,62],['unknown',1,0,59,60]].map(v=>pair(...v))
      console.log(mode==='--json'?JSON.stringify(rows):rows.map(card).join('\n\n'))
    } else {
      const [word,...numbers]=args
      const road=({offen:'open',gesperrt:'closed',unklar:'unknown'})[word]
      const sweep=mode==='--fenster'
      const expected=sweep?3:4
      if((!sweep&&mode!=='--probe')||![expected,expected+1].includes(numbers.length)||
          !numbers.every(s=>/^(0|[1-9]\d*)$/.test(s))) throw RangeError('Check arguments')
      const values=numbers.map(Number)
      console.log(sweep?JSON.stringify(windows(road,...values)):card(createPair()(road,...values)))
    }
  } catch {
    console.error('Keine Zusage. Straßenlage, Wartezeiten und beide Termine prüfen.')
    process.exitCode=2
  }
}
