// Standalone research model. The apps and their approved runtime policy are untouched.
function makeGraph({nodes,edges}) {
  const adjacency=nodes.map(()=>[]), incoming=nodes.map(()=>[])
  edges.forEach(([a,b,,,,f,r],i)=>{
    if(f>=0){adjacency[a].push([i,b,f]);incoming[b].push([i,a,f])}
    if(r>=0){adjacency[b].push([i,a,r]);incoming[a].push([i,b,r])}
  })
  // The trace, inspector and solver use the same decision. Keep source evidence
  // separate from hypothetical limits, even when both result in the same speed.
  function resolve(index,speed,settings,direction){
    const [, ,id,,road,,,tags]=edges[index]
    const key='maxspeed:'+direction+':conditional'
    const source=tags[key]?key:tags['maxspeed:conditional']?'maxspeed:conditional':null
    const raw=source?tags[source]:null
    const allowed=speed>=0
    const fallback=allowed?(speed|| (road==='living_street'?7:30)):null
    let kmh=fallback, evidence=speed?'mapped':'assumed'
    const rule={source,raw,kind:raw?'unresolved':'none',active:null}
    const match=raw?.match(/^(\d+) @ \((Mo-Fr )?(\d\d):(\d\d)-(\d\d):(\d\d)\)$/)
    if(match){
      const [,value,week,startHour,startMin,endHour,endMin]=match
      const start=startHour*60+Number(startMin),end=endHour*60+Number(endMin)
      const now=settings.hour*60+(settings.minute??0)
      const within=start>end ? now>=start||now<end : now>=start&&now<end
      if(+value>0 && +startHour<24 && +endHour<24 && +startMin<60 && +endMin<60 && start!==end && !(week && start>end)){
        Object.assign(rule,{kind:'time',startMinute:start,endMinute:end,weekdayOnly:!!week,
          overnight:start>end,active:within&&(!week||settings.weekday),kmh:+value})
      }
    } else if(raw&&/^\d+ @ wet$/.test(raw)&&parseInt(raw,10)>0){
      Object.assign(rule,{kind:'wet',active:settings.wet,kmh:parseInt(raw,10)})
    }
    if(rule.active){kmh=rule.kmh;evidence=rule.kind}
    if(rule.kind==='unresolved')evidence='unresolved'
    const cap=id===settings.way&&settings.limit>=0?settings.limit:null
    const effective=(!allowed||cap===0)?null:cap===null?kmh:Math.min(kmh,cap)
    return {direction,allowed,baseKmh:speed>0?speed:null,fallbackKmh:fallback,assumed:speed===0,
      rule,sourceEvidence:allowed?evidence:'forbidden',beforeKmh:allowed?kmh:null,
      interventionKmh:cap,kmh:effective,
      evidence:!allowed?'forbidden':cap===0?'closed':cap!==null?'scenario':evidence}
  }
  function evaluate(index,speed,settings,direction){
    const {kmh,evidence}=resolve(index,speed,settings,direction)
    return kmh===null?null:{kmh,evidence}
  }
  function inspect(index,settings){
    const e=edges[index]
    return {edge:index,way:e[2],name:e[3],road:e[4],from:e[0],to:e[1],meters:e[8],tags:e[7],
      forward:resolve(index,e[5],settings,'forward'),backward:resolve(index,e[6],settings,'backward')}
  }
  function route(from,to,settings,reverse=false) {
    const arcs=reverse?incoming:adjacency
    const queue=[],best=new Float64Array(nodes.length).fill(Infinity),prev=[]
    // Minimum binary heap ordered by travel seconds.
    function push(pair){
      let j=queue.length
      while(j>0){
        const p=(j-1)>>1
        if(queue[p][0]<=pair[0]) break
        queue[j]=queue[p];j=p
      }
      queue[j]=pair
    }
    function pop(){
      const top=queue[0],last=queue.pop()
      if(queue.length){
        let j=0
        while(2*j+1<queue.length){
          let k=j*2+1
          if(k+1<queue.length&&queue[k+1][0]<queue[k][0])k++
          if(last[0]<=queue[k][0]) break
          queue[j]=queue[k];j=k
        }
        queue[j]=last
      }
      return top
    }
    best[from]=0;push([0,from])
    while(queue.length){
      const [elapsed,a]=pop()
      if(elapsed>best[a])continue
      if(a===to)break
      for(const [i,b,k] of arcs[a]){
        const v=evaluate(i,k,settings,(reverse?b:a)===edges[i][0]?'forward':'backward')
        if(!v)continue
        const score=elapsed+edges[i][8]*3.6/v.kmh
        if(score>=best[b])continue
        best[b]=score
        if(to!==undefined)prev[b]={edge:i,from:a,to:b,...v}
        push([score,b])
      }
    }
    if(to===undefined)return best
    if(!isFinite(best[to]))return null
    const steps=[]
    for(let i=to;i!==from;i=prev[i].from)steps.push(prev[i])
    return {seconds:best[to],meters:steps.reduce((s,p)=>s+edges[p.edge][8],0),steps:steps.reverse()}
  }
  function nearest(x,y){
    let min=Infinity, id
    nodes.forEach(([nx,ny],i)=>{
      const d=(nx-x)**2+(ny-y)**2
      if(d<min&&adjacency[i].length){min=d;id=i}
    })
    return id
  }
  // Incoming arcs retain the original direction's cost, including conditions.
  const distances=(origin,settings,reverse=false)=>route(origin,undefined,settings,reverse)
  return {route,nearest,evaluate,inspect,distances}
}
if(typeof module!=='undefined') module.exports=makeGraph
