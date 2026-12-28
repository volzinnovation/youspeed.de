'use strict'
// Offline scenario model. The dock and both access legs are wholly invented.

function charging(capacity,arrival,target,power,curve){
  if(![capacity,arrival,target,power].every(Number.isFinite)||capacity<=0||power<=0||
     Math.min(arrival,target)<0||Math.max(arrival,target)>capacity||
     !Array.isArray(curve)||!curve.length)return null
  let lower=0,seconds=0
  const bands=[]
  for(const band of curve){
    if(!Array.isArray(band)||band.length!==2)return null
    const [upper,limit]=band
    if(!Number.isFinite(upper)||!Number.isFinite(limit)||upper<=lower||upper>1||limit<=0)return null
    const kWh=Math.min(target,upper*capacity)-Math.max(arrival,lower*capacity)
    if(kWh>0){
      const kW=Math.min(power,limit)
      const duration=kWh*3600/kW
      bands.push({kWh,kW,seconds:duration})
      seconds+=duration
    }
    lower=upper
  }
  if(lower!==1||!Number.isFinite(seconds))return null
  return {bands,seconds,addedKWh:Math.max(target-arrival,0)}
}

function experiment(data){
  const net=typeof module==='undefined'?timedNetwork(data,makeGraph):
    require('./journey.js').timedNetwork(data,require('./graph.js'))
  const ways=new Set(data.edges.map(row=>row[2]))
  const validNode=n=>Number.isInteger(n)&&n>=0&&n<data.nodes.length
  const fail=(reason,status='abstain')=>({synthetic:true,status,reason})

  function run(plan,dockBy,addedKWh=null){
    const {from,to,stop,start,day,wet,flip,closures,initialKWh,capacityKWh,
      targetKWh,reserveKWh,whPerKm,queueSeconds}=plan
    if(stop?.kind!=='synthetic-connector'||stop.evidence==='proximity_only')
      return fail('unverified-entrance')
    if(![from,to,stop.node].every(validNode))return fail('unknown-node')
    if(![stop.eachWayMeters,stop.eachWaySeconds].every(x=>Number.isFinite(x)&&x>0))
      return fail('unknown-connector')
    if(!Number.isInteger(start)||start<0||start>=86400||!Number.isInteger(day)||day<0||day>6||
       typeof wet!=='boolean'||(flip!==null&&(!Number.isInteger(flip)||flip<=0)))
      return fail('unknown-clock-or-weather')
    if(!Array.isArray(closures)||!closures.every(id=>ways.has(id)))return fail('unknown-closure')
    const upperTarget=addedKWh===null?targetKWh:initialKWh+addedKWh
    if(![capacityKWh,initialKWh,reserveKWh,upperTarget,whPerKm].every(Number.isFinite)||
       capacityKWh<=0||whPerKm<=0||reserveKWh<0||reserveKWh>capacityKWh||
       Math.min(initialKWh,upperTarget)<0||Math.max(initialKWh,upperTarget)>capacityKWh)
      return fail('unknown-battery')
    if(!Number.isFinite(queueSeconds)||queueSeconds<0)return fail('unknown-queue')
    const clock={day,start,wet,flip,closedWays:new Set(closures)}
    function paths(a,b,offset=0){
      if(dockBy!==null)return net.frontier(a,b,clock,offset)
      const fastest=net.leg(a,b,clock,offset)
      return fastest?[fastest]:[]
    }
    const incoming=paths(from,stop.node)
    if(!incoming)return fail('search-limit')
    if(!incoming.length)return fail('no-supported-inbound-path')
    const energy=meters=>(meters+stop.eachWayMeters)*whPerKm/1e6
    const viable=incoming.filter(p=>initialKWh-energy(p.meters)>=reserveKWh-1e-9)
    if(!viable.length)return fail('reserve-before-charge','infeasible')
    // Adding the connector can place an exact decimal tie one binary
    // rounding step beyond the inclusive limit. Allow only arithmetic noise.
    const timely=viable.filter(p=>{
      const dock=p.seconds+stop.eachWaySeconds
      return dockBy===null||dock<=dockBy||dock-dockBy<=4*Number.EPSILON*dock
    })
    if(!timely.length)return fail('stale-at-dock')
    const outcomes=timely.map(inbound=>through(plan,paths,energy,inbound,addedKWh))
    if(outcomes.some(row=>row.reason==='search-limit'))return fail('search-limit')
    const feasible=outcomes.filter(row=>row.status==='modeled')
    return feasible.sort((a,b)=>a.seconds-b.seconds)[0]??
      outcomes.find(row=>row.status==='abstain')??outcomes[0]
  }

  function through(plan,paths,energy,inbound,addedKWh){
    const {stop,to,start,initialKWh,reserveKWh,capacityKWh,queueSeconds,curve}=plan
    const remaining=initialKWh-energy(inbound.meters)
    // At an exact target, subtracting road consumption can leave a binary
    // rounding residue that would trigger an entire queue. Scale by the
    // pre-subtraction energy. A fixed addition never uses this comparison.
    const gap=addedKWh===null?plan.targetKWh-remaining:0
    const roundedShort=gap>0&&gap<=4*Number.EPSILON*initialKWh
    const atDockKWh=Math.max(reserveKWh,roundedShort?plan.targetKWh:remaining)
    const targetKWh=addedKWh===null?plan.targetKWh:atDockKWh+addedKWh
    const charge=charging(capacityKWh,atDockKWh,targetKWh,stop.powerKW,curve)
    if(!charge)return fail('unknown-charging-curve-or-power')
    const wait=charge.addedKWh>0?queueSeconds:0
    const resume=inbound.seconds+2*stop.eachWaySeconds+wait+charge.seconds
    if(!Number.isFinite(resume)||resume>86400)return fail('stop-outside-one-day-model')
    const outgoing=paths(stop.node,to,resume)
    if(!outgoing)return fail('search-limit')
    if(!outgoing.length)return fail('no-supported-outbound-path')
    if(resume+outgoing[0].seconds>86400)return fail('journey-outside-one-day-model')
    const after=p=>atDockKWh+charge.addedKWh-energy(p.meters)
    const outbound=outgoing.find(p=>after(p)>=reserveKWh-1e-9)
    if(!outbound)return fail('reserve-after-charge','infeasible')
    if(resume+outbound.seconds>86400)return fail('journey-outside-one-day-model')
    const finalKWh=Math.max(reserveKWh,after(outbound))
    const describe=leg=>({
      seconds:leg.seconds,meters:leg.meters,sections:leg.steps.map(s=>s.arc.edge),
      changes:leg.steps.flatMap(s=>s.parts.slice(1).map(p=>({
        section:s.arc.edge,elapsed:p.enter,kmh:p.kmh
      })))
    })
    return {synthetic:true,status:'modeled',seconds:resume+outbound.seconds,
      arrival:start+resume+outbound.seconds,atDockKWh,finalKWh,charge,wait,
      connectorSeconds:2*stop.eachWaySeconds,resume,
      inbound:describe(inbound),outbound:describe(outbound)}
  }

  // Preserve the original fastest-per-leg baseline for existing replays.
  function simulate(plan){ return run(plan,null) }
  function reserve(plan,dockBy=86400){
    if(!Number.isFinite(dockBy)||dockBy<0)return fail('unknown-dock-limit')
    return run(plan,dockBy)
  }

  // A5 requests a fixed *addition*, so the target must follow each
  // inbound path. A single power band makes dwell independent of distance.
  function addEnergy(plan,dockBy,addedKWh){
    if(!Number.isFinite(dockBy)||dockBy<0)return fail('unknown-dock-limit')
    if(!Number.isFinite(addedKWh)||addedKWh<=0||
       !Array.isArray(plan.curve)||plan.curve.length!==1||plan.curve[0]?.[0]!==1)
      return fail('unsupported-addition')
    return run(plan,dockBy,addedKWh)
  }

  // Enumerate the chosen cases. No interpolation or probability assumptions.
  function sample(base,departures,cases){
    if(!Array.isArray(departures)||!departures.length||!Array.isArray(cases)||!cases.length)
      throw RangeError('Missing departure or scenario')
    return departures.map(start=>{
      const outcomes=cases.map(options=>simulate({...base,...options,start}))
      const arrivals=outcomes.filter(row=>row.status==='modeled').map(row=>row.arrival)
      return {start,outcomes,modeled:arrivals.length,
        arrivalRange:arrivals.length===cases.length?[Math.min(...arrivals),Math.max(...arrivals)]:null}
    })
  }
  return {simulate,sample,reserve,addEnergy}
}

function demonstration(data){
  const base={from:2644,to:6256,day:0,wet:false,flip:null,capacityKWh:60,targetKWh:48,
    reserveKWh:4,whPerKm:200,
    stop:{kind:'synthetic-connector',node:5026,powerKW:100,eachWayMeters:80,eachWaySeconds:30}}
  const cases=[]
  for(const initialKWh of [30,39])for(const queueSeconds of [0,300])
    for(const curve of [[[1,100]],[[0.6,110],[0.8,60],[1,30]]])
      for(const closures of [[],[334699573]])
        cases.push({initialKWh,queueSeconds,curve,closures})
  const departures=[40,45,50,55].map(minute=>21*3600+minute*60)
  return {synthetic:true,warning:'Simulation only. No verified entrance or navigation.',
    source:data.source,roadSha256:data.sha256,attribution:'© OpenStreetMap contributors, ODbL 1.0',
    base,cases,windows:experiment(data).sample(base,departures,cases)}
}

if(typeof module!=='undefined'&&require.main===module){
  const raw=require('node:fs').readFileSync(require('node:path').join(__dirname,'karlsruhe.js'),'utf8')
  const data=JSON.parse(raw.trim().replace(/^const region = /,'').replace(/;$/,''))
  console.log(JSON.stringify(demonstration(data),null,2))
}

if(typeof module!=='undefined')module.exports={charging,experiment,demonstration}
