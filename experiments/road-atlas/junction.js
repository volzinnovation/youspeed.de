'use strict'
// An isolated sensitivity experiment. Never edit the baseline graph or the source arrays.
function makeJunctionStudy(region, makeGraph) {
  const {nodes, edges} = region
  const day = {hour:12, minute:0, weekday:true, wet:false}
  const geometry = (g, edge) => [g.nodes[edge[0]], ...edge[9], g.nodes[edge[1]]]
  const distance = (a,b) => Math.hypot(b[0]-a[0], b[1]-a[1])
  const length = path => path.slice(1).reduce((s,p,k)=>s+distance(path[k],p),0)
  const cross = ([x,y],[u,v]) => x*v-y*u
  const delta = (a,b) => [b[0]-a[0], b[1]-a[1]]

  function crossing(paths) {
    // Only a unique, strictly interior intersection. Do not join touching or parallel lines.
    const [p,q] = paths, hits = []
    for (let i=1;i<p.length;i++) for (let j=1;j<q.length;j++) {
      const a=p[i-1], b=q[j-1], r=delta(a,p[i]), s=delta(b,q[j])
      const det=cross(r,s)
      if (!det) continue
      const t=cross(delta(a,b),s)/det, u=cross(delta(a,b),r)/det
      if (t>0 && t<1 && u>0 && u<1)
        hits.push({point:[a[0]+t*r[0], a[1]+t*r[1]], cuts:[i,j]})
    }
    if (hits.length!==1) throw Error('Expected exactly one interior crossing')
    return hits[0]
  }

  function join(sections) {
    const paths = sections.map(i=>geometry(region,edges[i]))
    const {point,cuts} = crossing(paths)
    const changed = edges.slice(), via = nodes.length
    sections.forEach((i,k)=>{
      const e=edges[i], path=paths[k], cut=cuts[k]
      const meters=e[8]*length([...path.slice(0,cut),point])/length(path)
      const left=e.slice(), right=e.slice()
      left[1]=right[0]=via
      left[8]=meters
      right[8]=e[8]-meters
      left[9]=path.slice(1,cut)
      right[9]=path.slice(cut,-1)
      changed[i]=left
      changed.push(right)
    })
    return {nodes:[...nodes,point],edges:changed,point}
  }

  function solve(g,from,to,noReturn,omit) {
    // When turns matter, entering a node via two different sections must
    // produce two distinct states. Retain the original orientation and tags
    // so the existing speed solver still sees forward and backward correctly.
    let model=g, origin=from, destination=to, originals=null
    if (omit || noReturn) {
      const via=g.nodes.map(()=>[]), states=[g.nodes[from],g.nodes[to]]
      origin=0
      destination=1
      via[from].push({state:origin,previous:-1})
      const directions=[]
      g.edges.forEach((edge,i)=>{
        for (const dir of [0,1]) {
          if (edge[5+dir]<0) continue
          const a=edge[dir], b=edge[1-dir]
          const state=b===to ? destination : states.push(g.nodes[b])-1
          if (b!==to) via[b].push({state,previous:i})
          directions.push({a,dir,i,state})
        }
      })
      const transitions=[]
      originals=[]
      for (const {a,dir,i,state} of directions) {
        for (const {state:entry,previous} of via[a]) {
          if (noReturn && i===previous) continue
          if (omit && previous===omit[0] && i===omit[1] && a===g.edges[i][0]) continue
          const e=g.edges[i].slice()
          e[dir]=entry
          e[1-dir]=state
          e[6-dir]=-1
          transitions.push(e)
          originals.push(i)
        }
      }
      model={nodes:states,edges:transitions}
    }
    const route=makeGraph(model).route(origin,destination,day)
    if (!route) return null
    const steps=route.steps.map(s=>{
      const edge=originals ? originals[s.edge] : s.edge
      const dir=model.edges[s.edge][0]===s.from ? 0 : 1
      return {...s,edge,from:g.edges[edge][dir],to:g.edges[edge][1-dir]}
    })
    const paths=steps.map(s=>geometry(g,g.edges[s.edge]))
    const reversals=steps.filter((s,k)=>k && s.edge===steps[k-1].edge)
    return {...route,steps,paths,reversals}
  }

  function compare({sections,kind},reverse=false,noReturn=false) {
    const [i,j]=sections
    if (i===j || edges[i][5]<0 || edges[j][5]<0) throw Error('Expected distinct forward arcs')
    const add=kind==='crossing'
    if (!add && edges[i][1]!==edges[j][0]) throw Error('Disjoint sections')
    const edited=add ? join(sections) : region
    let from=edges[i][0], to=edges[j][1]
    if (reverse) [from,to]=[to,from]
    if (from===to) throw Error('Expected distinct journey endpoints')
    return {from,to,point:add ? edited.point : nodes[edges[i][1]],
      before:solve(region,from,to,noReturn,null),
      after:solve(edited,from,to,noReturn,add ? null : sections)}
  }
  return {compare,join,geometry,solve}
}
if (typeof module!=='undefined') module.exports=makeJunctionStudy
