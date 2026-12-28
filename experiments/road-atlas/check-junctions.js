'use strict'
// Offline, no generated routes are used as model inputs.
const assert=require('node:assert/strict')
const fs=require('node:fs')
const path=require('node:path')
const {createHash}=require('node:crypto')
const makeGraph=require('./graph')
const study=require('./junction')
const read=file=>fs.readFileSync(path.join(__dirname,file),'utf8')
const decode=src=>JSON.parse(src.slice(src.indexOf('=')+1).trim().replace(/;$/,''))
const data=decode(read('junction-data.js')), region=decode(read('karlsruhe.js'))
const scenario=study(region,makeGraph)
const close=(a,b)=>assert.ok(a===b||Math.abs(a-b)<1e-7,a+' vs '+b)
const day={hour:12,minute:0,weekday:true,wet:false}
const raw=JSON.stringify(region)
assert.equal(createHash('sha256').update(read('karlsruhe.js')).digest('hex'),data.atlasSha256)
assert.equal(data.sourceSha256,region.sha256)
assert.deepEqual(data.cases.map(c=>[c.kind,c.sourceNode,!!c.linkKey,c.successor,c.nodeBarrier]),[
  ['crossing',null,false,undefined,undefined],['portal',24938195,true,'certified',0],
  ['interior',14581144,false,'stop',0],['turn',1697635723,true,'stop',1]
])
assert.deepEqual(data.cases.map(c=>c.tunnel),[['yes',null],[null,'yes'],[null,null],[null,null]])
assert.deepEqual(data.cases[3].wayBarrier,[1,1])

// Independent FIFO relaxation over the actual node and the preceding section.
// Shares the speed inspector but never builds the study's expanded graph.
function reference(g,from,to,noReturn,omit){
  const graph=makeGraph(g)
  const adj=g.nodes.map(()=>[])
  g.edges.forEach((edge,i)=>{
    const info=graph.inspect(i,day)
    for (const [a,b,{kmh}] of [[edge[0],edge[1],info.forward],[edge[1],edge[0],info.backward]]){
      if (kmh!==null) adj[a].push({i,b,cost:edge[8]*3.6/kmh})
    }
  })
  const best=g.nodes.map(()=>new Map()), q=[[from,-1,0]]
  best[from].set(-1,0)
  let result=Infinity
  for (let k=0;k<q.length;k++){
    const [a,last,seconds]=q[k]
    if (seconds!==best[a].get(last) || seconds>=result) continue
    for (const {i,b,cost} of adj[a]){
      if (noReturn && i===last) continue
      if (omit && a===g.edges[omit[0]][1] && last===omit[0] && i===omit[1]) continue
      const t=seconds+cost
      if (t>=(best[b].get(i)??Infinity)) continue
      best[b].set(i,t)
      if (b===to) result=Math.min(result,t)
      else q.push([b,i,t])
    }
  }
  return result
}

function verify(route,g,from,to,noReturn,omit){
  close(route?.seconds??Infinity,reference(g,from,to,noReturn,omit))
  if (!route) return
  const graph=makeGraph(g)
  let cursor=from,time=0,meters=0,last=-1
  for (const s of route.steps){
    assert.equal(s.from,cursor)
    const edge=g.edges[s.edge], dir=edge[0]===s.from ? 0 : 1
    assert.deepEqual([s.from,s.to],[edge[dir],edge[1-dir]])
    if (noReturn) assert.notEqual(s.edge,last)
    if (omit && last===omit[0] && s.from===g.edges[last][1]) assert.notEqual(s.edge,omit[1])
    const allowed=graph.inspect(s.edge,day)[dir?'backward':'forward']
    assert.ok(allowed.allowed)
    assert.equal(s.kmh,allowed.kmh)
    time+=edge[8]*3.6/allowed.kmh
    meters+=edge[8]
    cursor=s.to
    last=s.edge
  }
  assert.equal(cursor,to)
  close(time,route.seconds)
  close(meters,route.meters)
}

const expected=[
  [194.0256,26.811897489330196,26.811897489330196],
  [8.388,233.67874285714285,233.67874285714285],
  [25.752,38.592,Infinity],
  [14.3592,14.8872,32.9808]
]
for (const [idx,item] of data.cases.entries()){
  assert.deepEqual(item.sections.map(i=>region.edges[i][2]),item.ways)
  const crossing=item.kind==='crossing'
  const edit=crossing ? scenario.join(item.sections) : region
  for (const reverse of [false,true]) for (const noReturn of [false,true]){
    const {from,to,before,after}=scenario.compare(item,reverse,noReturn)
    verify(before,region,from,to,noReturn,null)
    verify(after,edit,from,to,noReturn,crossing?null:item.sections)
    if (reverse) close(before.seconds,after.seconds)
    else {
      close(before.seconds,expected[idx][0])
      close(after?.seconds??Infinity,expected[idx][1+Number(noReturn)])
      if (idx>=2 && !noReturn){
        assert.deepEqual(after.reversals.map(s=>region.edges[s.edge][8]),idx===2?[53.5]:[2.2])
      }
    }
  }
}
assert.equal(JSON.stringify(region),raw)
const merged=scenario.join(data.cases[0].sections)
close(merged.point[0],-723.2083711398)
close(merged.point[1],-607.1385153007)
for (const [k,i] of data.cases[0].sections.entries()){
  const a=merged.edges[i], b=merged.edges[region.edges.length+k]
  assert.equal(a[1],b[0])
  close(a[8]+b[8],region.edges[i][8])
  for (const half of [a,b]) assert.deepEqual(half.slice(2,8),region.edges[i].slice(2,8))
}

// Synthetic controls. A split single-direction crossing cannot be traversed backwards.
const edge=(a,b,i,meters,path=[])=>[a,b,i,'Test','residential',36,-1,{},meters,path]
const tiny={nodes:[[0,0],[10,0],[3,-2],[3,8]],edges:[edge(0,1,1,10,[[2,0]]),edge(2,3,2,10)]}
const toy=study(tiny,makeGraph)
const fake={kind:'crossing',sections:[0,1]}
assert.equal(toy.compare(fake).before,null)
close(toy.compare(fake).after.seconds,1.1) // 11 metres at 10 m/s
assert.equal(toy.compare(fake,true).after,null)
for (const path of [[[3,0]],[[1,1],[9,-1]]]){
  const altered={...tiny,edges:[tiny.edges[0],edge(2,3,2,10,path)]}
  assert.throws(()=>study(altered,makeGraph).compare(fake),/interior crossing/)
}
// A slower arrival at the same node is necessary after removing just one turn.
const extra={nodes:[[0,0],[1,0],[2,0],[0,1]],edges:[
  edge(0,1,3,1),edge(1,2,4,1),edge(0,3,5,2),edge(3,1,6,2)
]}
const alt=study(extra,makeGraph).compare({kind:'turn',sections:[0,1]})
close(alt.before.seconds,0.2)
close(alt.after.seconds,0.5)
assert.deepEqual(alt.after.steps.map(s=>s.edge),[2,3,1])
console.log('Four real pairs, 32 route checks, 8 reverse controls, split and turn fixtures passed')
