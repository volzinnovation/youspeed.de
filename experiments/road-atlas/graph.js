// Standalone research model. The apps and their approved runtime policy are untouched.
function makeGraph({nodes,edges}) {
  const adjacency=nodes.map(()=>[])
  edges.forEach(([a,b,,,,f,r],i)=>{
    if(f>=0) adjacency[a].push([i,b,f])
    if(r>=0) adjacency[b].push([i,a,r])
  })
  function evaluate(index,speed,settings,direction){
    const [, ,id,,road,,,tags]=edges[index]
    const raw=tags["maxspeed:"+direction+":conditional"]||tags["maxspeed:conditional"]
    let kmh=speed|| (road==='living_street'?7:30)
    let evidence=speed?'mapped':'assumed'
    const match=raw?.match(/^(\d+) @ \((Mo-Fr )?(\d\d):(\d\d)-(\d\d):(\d\d)\)$/)
    if(match){
      const [,value,week,startHour,startMin,endHour,endMin]=match
      const start=startHour*60+Number(startMin),end=endHour*60+Number(endMin)
      const now=settings.hour*60
      const within=start>end ? now>=start||now<end : now>=start&&now<end
      if(within&&(!week||settings.weekday)){kmh=Number(value);evidence='time'}
    } else if(raw&&/^\d+ @ wet$/.test(raw)){
      if(settings.wet){kmh=parseInt(raw,10);evidence='wet'}
    } else if(raw) evidence='unresolved'
    if(id===settings.way){
      if(settings.limit===0)return null
      kmh=Math.min(kmh,settings.limit); evidence='scenario'
    }
    return {kmh,evidence}
  }
  function route(from,to,settings) {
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
      for(const [i,b,k] of adjacency[a]){
        const v=evaluate(i,k,settings,a===edges[i][0]?'forward':'backward')
        if(!v)continue
        const score=elapsed+edges[i][8]*3.6/v.kmh
        if(score>=best[b])continue
        best[b]=score
        prev[b]={edge:i,from:a,to:b,...v}
        push([score,b])
      }
    }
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
  return {route,nearest,evaluate}
}
if(typeof module!=='undefined') module.exports=makeGraph
