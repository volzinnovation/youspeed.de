'use strict'
// Hold the synthetic dock fixed between worlds. A2 still reroutes each road leg.
function failureStudy(data){
  const model=typeof module==='undefined'?experiment(data):require('./departures.js').experiment(data)
  const base={from:2644,to:6256,day:0,start:21*3600+48*60,wet:false,flip:null,
    capacityKWh:60,initialKWh:30,targetKWh:48,reserveKWh:4,whPerKm:200,curve:[[1,150]]}
  const docks=[['A',324,140],['B',2713,150],['C',5026,150]]
  const cases=[]
  for(const waitC of [0,120])for(const closures of [[],[4818690]])
    for(const waitA of [0,120])for(const waitB of [0,120])
      cases.push({closures,wait:{A:waitA,B:waitB,C:waitC}})
  const [x,y]=data.nodes[base.from]
  const alternatives=docks.map(([id,node,powerKW])=>{
    const stop={kind:'synthetic-connector',node,powerKW,eachWayMeters:80,eachWaySeconds:30}
    const [u,v]=data.nodes[node]
    const outcomes=cases.map(({wait,closures})=>model.simulate({...base,stop,closures,queueSeconds:wait[id]}))
    return {id,stop,straightMeters:Math.hypot(u-x,v-y),outcomes}
  })
  return {synthetic:true,warning:'No verified entrances. Simulation only. No navigation.',
    source:data.source,roadSha256:data.sha256,attribution:'© OpenStreetMap contributors, ODbL 1.0',
    base,cases,alternatives}
}

function evaluateChoices(study,deadline=22*3600+60,exposeC=false){
  if(!Number.isFinite(deadline)||deadline<study.base.start||typeof exposeC!=='boolean')
    throw RangeError('Invalid deadline or exposure')
  const indexes=study.cases.flatMap((c,i)=>exposeC||c.wait.C===0?[i]:[])
  if(!indexes.length||indexes[0]!==0||study.alternatives.length<2)
    throw RangeError('Missing reference case or alternatives')
  const byDock=study.alternatives.map(({id,straightMeters,outcomes})=>{
    const times=indexes.map(i=>{
      const row=outcomes[i]
      return row?.status==='modeled'&&Number.isFinite(row.arrival)?row.arrival:null
    })
    const complete=!times.includes(null)
    return {id,straightMeters,times,reference:times[0],
      worst:complete?Math.max(...times):null,misses:complete?times.filter(t=>t>deadline).length:null}
  })
  const result={synthetic:true,deadline,indexes,byDock,choices:null,pairs:[]}
  if(byDock.some(d=>d.worst===null||!Number.isFinite(d.straightMeters)))
    return {...result,status:'abstain',reason:'incomplete-comparison'}
  // Input order breaks exact ties. A deadline evaluates a fixed choice, never selects it.
  const least=key=>byDock.reduce((a,b)=>a[key]<=b[key]?a:b)
  const robust=least('worst'),fastest=least('reference'),nearest=least('straightMeters')
  result.choices={robust:robust.id,fastest:fastest.id,nearest:nearest.id}
  result.status=robust.worst<=deadline?'covered':'no-universal-choice'
  for(const [strategy,option] of Object.entries({fastest,nearest})){
    if(option.reference>=robust.reference||robust.reference>deadline)continue
    for(const [i,t] of option.times.entries()){
      if(t<=deadline||robust.times[i]>deadline)continue
      const outcomes=study.alternatives.find(d=>d.id===option.id).outcomes
      const first=outcomes[0],changed=outcomes[indexes[i]]
      // The fixed connector time cancels. A longer first leg can increase the charge.
      const changeSeconds={
        inbound:changed.inbound.seconds-first.inbound.seconds,
        charge:changed.charge.seconds-first.charge.seconds,
        wait:changed.wait-first.wait,
        outbound:changed.outbound.seconds-first.outbound.seconds
      }
      result.pairs.push({strategy,referenceCase:0,changedCase:indexes[i],changeSeconds,
        savedSeconds:robust.reference-option.reference,lateSeconds:t-deadline,
        robustMarginSeconds:deadline-robust.times[i]})
    }
  }
  return result
}

if(typeof module!=='undefined'&&require.main===module){
  const raw=require('node:fs').readFileSync(require('node:path').join(__dirname,'karlsruhe.js'),'utf8')
  const study=failureStudy(JSON.parse(raw.trim().replace(/^const region = /,'').replace(/;$/,'')))
  console.log(JSON.stringify({study,fixedC:evaluateChoices(study),
    exposedC:evaluateChoices(study,79260,true)},null,2))
}

if(typeof module!=='undefined')module.exports={failureStudy,evaluateChoices}
