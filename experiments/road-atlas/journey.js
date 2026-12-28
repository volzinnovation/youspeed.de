'use strict'
// Pairs are zero-based node indices in karlsruhe.js. The clock and weather
// changes are illustrative choices, not observations.
const journeyPairs=[
  {name:'Moltkestraße · Nachtbeginn',from:5026,to:6256,start:22*3600-8},
  {name:'Moltkestraße · Nachtende',from:5026,to:6256,start:6*3600-8},
  {name:'Kanalweg · Mo–Fr',from:3128,to:7791,start:7*3600-4},
  {name:'B 36 · Nässe',from:6487,to:7604,start:43200,flip:8},
  {name:'Rampe · Grundwert fehlt',from:1839,to:3147,start:43200,flip:8},
  {name:'Rampe · Bedingung offen',from:1019,to:394,start:43200}
]

function timedNetwork(data,makeGraph){
  const graph=makeGraph(data)
  const adj=data.nodes.map(()=>[])
  for(const [edge,row] of data.edges.entries()){
    const s=graph.inspect(edge,{hour:0,minute:0,weekday:true,wet:false})
    if(!(Number.isFinite(s.meters)&&s.meters>0))throw Error('Invalid section length')
    for(const [n,d] of [s.forward,s.backward].entries()){
      if(!d.allowed)continue
      const from=row[n], to=row[1-n]
      const {active,...rule}=d.rule // discard the inspector’s startup state
      adj[from].push({edge,from,to,meters:s.meters,direction:d.direction,
        rule,base:d.fallbackKmh,missing:d.assumed,unknown:d.rule.kind==='unresolved'})
    }
  }

  // Distances are integrated between consecutive events in local model time.
  // Midnight advances the weekday. It need not change the active rule.
  function traverse(arc,at,options,frozen,parts){
    const {day,start,wet,flip}=options
    const {base,meters,rule}=arc
    let left=meters,t=at
    while(left>0){
      const clock=frozen?0:t
      let active=null,next=Infinity
      if(rule.kind==='wet'){
        const changed=flip!==null && clock>=flip
        active=changed?!wet:wet
        if(!changed && flip!==null) next=flip
      }else if(rule.kind==='time'){
        const offset=Math.floor((start+clock)/86400)
        const midnight=offset*86400-start
        const local=clock-midnight
        const a=rule.startMinute*60,b=rule.endMinute*60
        const window=rule.overnight?local>=a||local<b:local>=a&&local<b
        active=window && (!rule.weekdayOnly||(day+offset)%7<5)
        next=midnight+Math.min(86400,local<a?a:Infinity,local<b?b:Infinity)
      }
      if(frozen)next=Infinity
      const kmh=active?rule.kmh:base
      const arrival=t+left*3.6/kmh
      // Snap equal exits to the event, avoiding a rounding-only extra part.
      const coincident=Math.abs(arrival-next)<1e-9
      const finished=arrival<next||coincident
      const length=finished?left:(next-t)*kmh/3.6
      const end=finished&&!coincident?arrival:next
      if(parts){
        const prev=parts.at(-1)
        if(prev && active===prev.active){
          prev.exit=end
          prev.meters+=length
        }else{
          const evidence=active?rule.kind:arc.unknown?'unresolved':arc.missing?'assumed':'mapped'
          parts.push({enter:t,exit:end,meters:length,kmh,active,evidence})
        }
      }
      left-=length
      t=end
    }
    return t
  }

  function replay(path,options,frozen,offset=0){
    let seconds=offset,meters=0
    const steps=path.map(arc=>{
      const parts=[],enter=seconds
      seconds=traverse(arc,enter,options,frozen,parts)
      meters+=arc.meters
      return {arc,enter,exit:seconds,parts}
    })
    return {steps,seconds:seconds-offset,meters}
  }

  // Positive, clock-dependent speeds give a FIFO network. Each earlier arrival
  // dominates every later arrival at the same node. Revisit improved labels.
  function solve(from,to,options,frozen,offset=0){
    const best=new Float64Array(adj.length).fill(Infinity)
    const prev=[],queue=[from],pending=new Uint8Array(adj.length)
    best[from]=offset
    for(let i=0;i<queue.length;i++){
      const u=queue[i]
      pending[u]=0
      if(best[u]>=best[to])continue
      for(const arc of adj[u]){
        if(options.closedWays?.has(data.edges[arc.edge][2]))continue
        if(options.strict&&(arc.missing||arc.unknown))continue
        const end=traverse(arc,best[u],options,frozen)
        if(end>=best[arc.to])continue
        prev[arc.to]=arc
        best[arc.to]=end
        if(!pending[arc.to]){
          queue.push(arc.to)
          pending[arc.to]=1
        }
      }
    }
    if(!Number.isFinite(best[to]))return null
    const path=[]
    for(let v=to;v!==from;v=prev[v].from)path.push(prev[v])
    return replay(path.reverse(),options,frozen,offset)
  }

  function validate(from,to,{day,start,wet,flip,strict}){
    if(![from,to,day,start].every(Number.isInteger)||!adj[from]||!adj[to]||
       day<0||day>6||start<0||start>=86400||typeof wet!=='boolean'||typeof strict!=='boolean'||
       flip!==null&&(!Number.isInteger(flip)||flip<=0))throw RangeError('Invalid trip settings')
  }

  function strictOptions(from,to,{day,start,wet,flip,closedWays},offset){
    const options={day,start,wet,flip,closedWays,strict:true}
    validate(from,to,options)
    if(!Number.isFinite(offset)||offset<0||!(closedWays instanceof Set))
      throw RangeError('Invalid elapsed time or closures')
    return options
  }

  // Steps keep the original departure clock. The leg duration excludes the offset.
  function leg(from,to,clock,offset=0){
    return solve(from,to,strictOptions(from,to,clock,offset),false,offset)
  }

  // FIFO alone does not preserve charge. Keep later arrivals that used less
  // distance. Every cycle returns later and longer than its own prefix.
  function frontier(from,to,clock,offset=0){
    const options=strictOptions(from,to,clock,offset)
    const labels=data.nodes.map(()=>[])
    const queue=[{node:from,time:offset,meters:0}]
    labels[from].push(queue[0])
    for(let i=0;i<queue.length;i++){
      const prev=queue[i]
      if(prev.node===to||!labels[prev.node].includes(prev))continue
      for(const arc of adj[prev.node]){
        if(arc.missing||arc.unknown||options.closedWays.has(data.edges[arc.edge][2]))continue
        const node=arc.to, meters=prev.meters+arc.meters
        const time=traverse(arc,prev.time,options,false)
        const dominates=p=>p.time<=time&&p.meters<=meters
        if(labels[node].some(dominates)||labels[to].some(dominates))continue
        // Never present a truncated search as a complete comparison.
        labels[node]=labels[node].filter(p=>p.time<time||p.meters<meters)
        if(queue.length>=50000||labels[node].length>=64)return null
        const next={node,time,meters,arc,prev}
        labels[node].push(next)
        queue.push(next)
      }
    }
    return labels[to].sort((a,b)=>a.time-b.time).map(label=>{
      const path=[]
      for(let p=label;p.prev;p=p.prev)path.push(p.arc)
      return replay(path.reverse(),options,false,offset)
    })
  }

  function compare(from,to,{day=0,start,wet=false,flip=null,strict=false}){
    const options={day,start,wet,flip,strict}
    validate(from,to,options)
    const fixed=solve(from,to,options,true)
    // Strict exclusions are independent of time, so reachability is identical.
    if(!fixed)return {fixed:null,same:null,timed:null}
    const same=replay(fixed.steps.map(s=>s.arc),options,false)
    const timed=solve(from,to,options,false)
    return {fixed,same,timed}
  }
  return {compare,leg,frontier}
}
if(typeof module!=='undefined')module.exports={timedNetwork,journeyPairs}
