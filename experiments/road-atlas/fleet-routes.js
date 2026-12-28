'use strict'
// A local consumer of the W3 body. This study accepts only the frozen cases.
const fleetRoutes = (() => {
  const node=typeof module!=='undefined'
  const samples=node?require('./fleet-samples.js'):fleetSamples
  const allowed=Object.values(samples).map(r=>JSON.stringify(r))
  const links=[
    {stop:'West',node:324,eachWaySeconds:60},
    {stop:'Mitte',node:2713,eachWaySeconds:180},
    {stop:'Ost',node:5026,eachWaySeconds:150}
  ]
  const ttl=900
  function study(data) {
    if(data.sha256!=='e973d279de2803b13037b9e87132be72f28a22d8f9c9bbef79d73093772b1849' ||
       data.source!=='mapdata/raw/baden-wuerttemberg-260913.osm.pbf')
      throw RangeError('Unexpected road source')
    const model=node?require('./departures.js').experiment(data):experiment(data)
    const net=node?require('./journey.js').timedNetwork(data,require('./graph.js')):timedNetwork(data,makeGraph)
    return function plan(feed,age=60,closure=false,limits=null) {
      const result={synthetic:true,selected:null,age,ttl,closure,roadSha256:data.sha256,
        alternatives:links.map(link=>({stop:link.stop,reason:'invalid-feed'}))}
      if(!allowed.includes(JSON.stringify(feed)))return {...result,reason:'invalid-feed'}
      const stopAll=reason=>({...result,reason,alternatives:links.map(({stop})=>({stop,reason}))})
      if(!Number.isSafeInteger(age)||age<0)return stopAll('invalid-clock')
      if(typeof closure!=='boolean')return stopAll('unknown-closure')
      // The W3 window ends at 00:00 Berlin time on Sunday 27 December.
      if(age>ttl)return stopAll('stale-at-start')
      const base={day:6,start:age,wet:false,flip:null,from:2644,to:6256,
        closures:closure?[4818690]:[],capacityKWh:60,initialKWh:18,reserveKWh:4,
        whPerKm:200,curve:[[1,feed.request.vehicle_kw]]}
      if(limits!==null){
        if(!Number.isSafeInteger(limits.initialMilliWh)||limits.initialMilliWh<0||
           limits.initialMilliWh>30000000||!Number.isSafeInteger(limits.feedThroughUs)||
           limits.feedThroughUs<0||limits.feedThroughUs>ttl*1e6)return stopAll('invalid-limits')
        if(age*1e6>limits.feedThroughUs)return stopAll('stale-at-start')
        base.initialKWh=limits.initialMilliWh/1e6
      }
      const clock={...base,closedWays:new Set(base.closures)}
      result.asOf=feed.as_of_exclusive
      result.upstream=feed.reason
      result.alternatives=links.map(link=>{
        const row=feed.alternatives.find(r=>r.stop===link.stop)
        const out={stop:link.stop,state:row.state,coverage:row.coverage}
        if(row.eligibility!=='free')return {...out,reason:row.eligibility}
        const stop={...link,kind:'synthetic-connector',eachWayMeters:80,powerKW:row.available_kw}
        // The W3 delay already includes the fictional access in both directions.
        const wait=row.delay_s-2*link.eachWaySeconds
        let drive
        if(limits!==null){
          const dockBy=(limits.feedThroughUs-age*1e6)/1e6
          drive=queueSeconds=>model.addEnergy({...base,stop,queueSeconds},dockBy,feed.request.energy_kwh)
        }else{
          const inbound=net.leg(base.from,link.node,clock)
          if(!inbound)return {...out,reason:'no-inbound'}
          const ageAtDock=age+inbound.seconds+link.eachWaySeconds
          if(ageAtDock>ttl)return {...out,ageAtDock,reason:'stale-at-dock'}
          // Exactly the requested energy is added after inbound consumption.
          const targetKWh=base.initialKWh-(inbound.meters+stop.eachWayMeters)*base.whPerKm/1e6+
            feed.request.energy_kwh
          drive=queueSeconds=>model.simulate({...base,stop,targetKWh,queueSeconds})
        }
        const fast=drive(wait), slow=drive(wait+row.uncertainty_s)
        if(fast.status!=='modeled'||slow.status!=='modeled'){
          const detail=fast.reason||slow.reason
          return limits!==null?{...out,reason:detail}:{...out,reason:'unsupported-route',detail}
        }
        // Never rely on knowing the queue in advance to choose the approach.
        if(limits!==null&&fast.inbound.sections.join()!==slow.inbound.sections.join())
          return {...out,reason:'different-approaches'}
        const dock=age+fast.inbound.seconds+link.eachWaySeconds
        const ageAtDock=limits===null?dock:Math.min(dock,limits.feedThroughUs/1e6)
        return {...out,reason:'candidate',ageAtDock,connector:stop,
          min:fast.arrival,max:slow.arrival,fast,slow}
      })
      const candidates=result.alternatives.filter(r=>r.reason==='candidate').sort((a,b)=>a.min-b.min)
      if(feed.decision!=='ranked')result.reason=feed.reason
      else if(result.alternatives.some(r=>['search-limit','different-approaches'].includes(r.reason)))
        result.reason='incomplete-search'
      else if(candidates.length<2)result.reason='too-few-routes'
      else if(candidates[0].max>=candidates[1].min)result.reason='overlap'
      else {
        result.reason='separated'
        result.selected=candidates[0].stop
      }
      for(const row of candidates)
        row.reason=!result.selected?'no-ranking':row.stop===result.selected?'selected':'later'
      return result
    }
  }
  return {study}
})()

if(typeof module!=='undefined')module.exports=fleetRoutes
if(typeof module!=='undefined'&&require.main===module){
  const raw=require('node:fs').readFileSync(require('node:path').join(__dirname,'karlsruhe.js'),'utf8')
  const plan=fleetRoutes.study(JSON.parse(raw.trim().replace(/^const region = /,'').replace(/;$/,'')))
  const samples=require('./fleet-samples.js')
  const cases=Object.keys(samples).map(id=>[id,plan(samples[id])])
  cases.push(['stale',plan(samples.holiday,901)],['closure',plan(samples.holiday,60,true)])
  console.log(JSON.stringify(Object.fromEntries(cases),null,2))
}
