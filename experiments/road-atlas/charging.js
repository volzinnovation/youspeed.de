// Fixed associations. A closure may make a site unreachable, but cannot move it.
function associateSites({nodes,edges},sites){
  const radius=75,margin=10
  const lines=[]
  edges.forEach(([a,b,way,,road,f,r,,,middle],edge)=>{
    if(road==='trunk'||road.endsWith('_link')||(f<0&&r<0))return
    const points=[nodes[a],...middle,nodes[b]]
    for(let i=1;i<points.length;i++){
      const [x,y]=points[i-1],[u,v]=points[i],dx=u-x,dy=v-y
      if(!dx&&!dy)continue
      lines.push({x,y,dx,dy,edge,way,x0:Math.min(x,u)-radius,x1:Math.max(x,u)+radius,
        y0:Math.min(y,v)-radius,y1:Math.max(y,v)+radius})
    }
  })
  return sites.map(([x,y,kw,origin,providers],index)=>{
    const byWay=new Map()
    for(const segment of lines){
      if(x<segment.x0||x>segment.x1||y<segment.y0||y>segment.y1)continue
      const {x:a,y:b,dx,dy,edge,way}=segment
      const t=Math.max(0,Math.min(1,((x-a)*dx+(y-b)*dy)/(dx*dx+dy*dy)))
      const u=a+t*dx,v=b+t*dy,meters=Math.hypot(u-x,v-y)
      if(meters<=radius&&meters<(byWay.get(way)?.meters??Infinity))
        byWay.set(way,{edge,way,meters,foot:[u,v]})
    }
    const [first,second]=[...byWay.values()].sort((a,b)=>a.meters-b.meters||a.edge-b.edge)
    const status=!first?'far':second&&second.meters-first.meters<=margin?'ambiguous':'unique'
    return {id:index+1,x,y,kw,origin,providers,first,second,status}
  })
}

// Count only complete walks A -> section entry -> section exit -> B. Service
// roads, off-road access and charging times are outside this model.
function passBy(graph,sites,from,to,settings,budget){
  const start=graph.distances(from,settings),end=graph.distances(to,settings,true)
  const direct=start[to],counts={within:0,over:0,unreachable:0,far:0,ambiguous:0}
  const rows=sites.map(site=>{
    if(site.status!=='unique'){
      counts[site.status]++
      return {site,status:site.status}
    }
    const {from:a,to:b,forward,backward,meters}=graph.inspect(site.first.edge,settings)
    const seconds=Math.min(
      forward.kmh===null?Infinity:start[a]+meters*3.6/forward.kmh+end[b],
      backward.kmh===null?Infinity:start[b]+meters*3.6/backward.kmh+end[a])
    const extra=Number.isFinite(seconds)?Math.max(0,seconds-direct):Infinity
    const status=!Number.isFinite(extra)?'unreachable':extra<=budget+1e-7?'within':'over'
    counts[status]++
    return {site,status,seconds,extra}
  })
  return {direct,counts,rows}
}

function compareSites(graph,sites,from,to,base,scenario,minKw=0,budget=120){
  const eligible=sites.filter(site=>!minKw||site.kw>=minKw)
  const before=passBy(graph,eligible,from,to,base,budget)
  const after=scenario===base?before:passBy(graph,eligible,from,to,scenario,budget)
  let gained=0,lost=0
  const rows=after.rows.map((row,i)=>{
    const old=before.rows[i]
    if(row.status==='within'&&old.status!=='within')gained++
    if(row.status!=='within'&&old.status==='within')lost++
    return {...row,old}
  })
  // A slower baseline can increase the relative allowance. Hold the original
  // deadline fixed for a second comparison. No baseline route means no deadline.
  const ceiling=before.direct+budget
  const fixed=Number.isFinite(ceiling)?{
    ceiling,
    within:rows.filter(r=>Number.isFinite(r.seconds)&&r.seconds<=ceiling+1e-7).length
  }:null
  return {before,after,rows,gained,lost,fixed}
}
if(typeof module!=='undefined')module.exports={associateSites,compareSites}
