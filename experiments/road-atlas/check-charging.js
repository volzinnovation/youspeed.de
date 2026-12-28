'use strict'
const assert=require('node:assert/strict')
const read=name=>require('node:fs').readFileSync(require('node:path').join(__dirname,name),'utf8')
const makeGraph=require('./graph.js')
const {associateSites,compareSites}=require('./charging.js')
const region=JSON.parse(read('karlsruhe.js').replace(/^const region = /,'').replace(/;\s*$/,''))
const layer=JSON.parse(read('charging-sites.js').replace(/^const chargingSites = /,'').replace(/;\s*$/,''))
const pairs=JSON.parse(read('atlas.js').match(/^const pairs=(.*)$/m)[1])
const day={weekday:true,hour:12,minute:0,wet:false}
const close=(a,b)=>assert.ok(a===b||Math.abs(a-b)<1e-7,a+' != '+b)
function edge(a,b,way,overrides={}){
  const {road='residential',f=36,r=-1,tags={},path=[]}=overrides
  return [a,b,way,'X',road,f,r,tags,100,path]
}

// A curved way, split into two sections, and an unrelated parallel street.
// The trunk is closer but excluded. Repeated coordinates have no length.
const shapes={
  nodes:[[0,100],[200,0],[300,0],[0,30],[300,30],[0,1],[300,1]],
  edges:[edge(0,1,1,{path:[[0,0],[0,0]]}),edge(1,2,1),edge(3,4,2),
         edge(5,6,3,{road:'trunk'}),edge(5,6,4,{road:'secondary_link'}),
         edge(5,6,5,{f:-1})]
}
const [foot,split,tie,margin,outside,exact,far]=associateSites(shapes,
  [[130,1],[200,0],[160,15],[160,10],[160,9.9],[160,-75],[160,-75.1]])
assert.deepEqual(foot.first,{edge:0,way:1,meters:1,foot:[130,0]})
assert.equal(split.status,'unique')
assert.equal(split.first.edge,0)
assert.equal(split.second.way,2)
assert.equal(tie.status,'ambiguous')
assert.equal(margin.status,'ambiguous')
assert.equal(outside.status,'unique')
assert.equal(exact.status,'unique')
assert.equal(far.status,'far')

// Entry 0, exit 2. One-way shortcut 0->2. Direction-specific clauses
// affect the last section in the incoming shortest-path computation.
const small={
  nodes:[[0,0],[100,0],[200,0],[100,250],[200,250]],
  edges:[edge(0,1,1),edge(1,2,2,{r:72,tags:{'maxspeed:forward:conditional':'18 @ wet'}}),
    edge(0,2,3,{path:[[0,-150],[200,-150]]}),edge(3,4,4)]
}
const fg=makeGraph(small)
const fixtures=associateSites(small,[[50,1,50],[150,2,150],[150,250,null],[100,0,22],[500,0,null]])
const wet={...day,wet:true}
const firstClosed={...wet,way:1,limit:0}
const run=compareSites(fg,fixtures,0,2,wet,firstClosed,0,20)
assert.equal(run.before.direct,10)
assert.equal(run.before.rows[0].extra,20)
assert.equal(run.before.rows[1].extra,20)
assert.equal(run.after.rows[1].extra,25) // shortcut then travel backward over section 2
assert.deepEqual(run.before.counts,{within:2,over:0,unreachable:1,ambiguous:1,far:1})
assert.deepEqual(run.after.counts,{within:0,over:1,unreachable:2,ambiguous:1,far:1})
assert.equal(run.lost,2)
assert.deepEqual(run.fixed,{ceiling:30,within:0})
assert.equal(compareSites(fg,fixtures,2,0,wet,wet).fixed,null)
assert.equal(compareSites(fg,fixtures,0,2,wet,wet,0,20).fixed.within,2)
assert.equal(compareSites(fg,fixtures,0,2,wet,wet,50,19).before.counts.over,2)
assert.equal(compareSites(fg,fixtures,0,2,wet,wet,150).rows.length,1)
assert.equal(compareSites(fg,fixtures,2,0,wet,wet).before.counts.unreachable,3)
for(const cfg of [wet,day,firstClosed,{...wet,way:2,limit:15}]){
  for(const a of small.nodes.keys())for(const b of small.nodes.keys()){
    const seconds=fg.route(a,b,cfg)?.seconds??Infinity
    close(fg.distances(a,cfg)[b],seconds)
    close(fg.distances(b,cfg,true)[a],seconds)
  }
}

// Independent queue-based shortest paths. Read directed speeds from the
// existing inspector, then relax an explicit list of weighted arcs.
function oracle(graph,origin,settings,reverse){
  const next=region.nodes.map(()=>[])
  for(const i of region.edges.keys()){
    const {from,to,forward,backward,meters}=graph.inspect(i,settings)
    for(const [a,b,d] of [[from,to,forward],[to,from,backward]]){
      if(d.kmh!==null)next[reverse?b:a].push([reverse?a:b,meters*3.6/d.kmh])
    }
  }
  const scores=region.nodes.map(()=>Infinity),queue=[origin]
  scores[origin]=0
  for(let i=0;i<queue.length;i++){
    const a=queue[i]
    for(const [b,cost] of next[a]){
      if(scores[b]<=scores[a]+cost)continue
      scores[b]=scores[a]+cost
      queue.push(b)
    }
  }
  const actual=graph.distances(origin,settings,reverse)
  scores.forEach((value,i)=>close(actual[i],value))
  return scores
}

assert.equal(layer.sha256,'8ca4fe0948f93c191a20a934c21efaa509c6022eb9d6e54f47b5ff691bd23f79')
assert.equal(layer.sites.length,192)
assert.equal(Object.keys(layer.sources).length,7)
for(const [x,y,kw,origin,providers] of layer.sites){
  assert.ok(Math.abs(x)<5110&&y>-5004&&y<4448)
  assert.ok(kw===null?!providers.length:kw>0&&providers.length)
  assert.ok(!providers.includes('de_woladen_bnetza_static_bundle'))
  for(const source of [origin,...providers]){
    const {publisher,url}=layer.sources[source]
    assert.ok(publisher&&url.startsWith('https://'))
  }
}
const graph=makeGraph(region),sites=associateSites(region,layer.sites)
assert.equal(sites.filter(s=>s.kw===null).length,123)
assert.equal(sites.filter(s=>s.kw>=50).length,38)
assert.equal(sites.filter(s=>s.kw>=150).length,32)
const expected=[[364582537,10,22,13,1],[813683742,22,21,0,1],[450125420,13,15,2,0],[540029308,14,14,0,0]]
assert.equal(pairs.length,expected.length)
for(const [index,[x,y,u,v]] of pairs.entries()){
  const a=graph.nearest(x,y),b=graph.nearest(u,v)
  const longest=graph.route(a,b,day).steps.reduce((a,b)=>region.edges[a.edge][8]>region.edges[b.edge][8]?a:b)
  const way=region.edges[longest.edge][2]
  for(const limit of [0,20]){
    const config={...day,way,limit}
    const {before,after,gained,lost,rows,fixed}=compareSites(graph,sites,a,b,day,config)
    if(limit===0){
      const summary=[way,before.counts.within,after.counts.within,gained,lost]
      assert.deepEqual(summary,expected[index])
      assert.equal(fixed.within,[8,18,10,13][index])
      console.log('way, before, after, gained, lost, fixed:',[...summary,fixed.within].join(', '))
    }
    for(const [result,settings] of [[before,day],[after,config]]){
      const start=oracle(graph,a,settings,false),end=oracle(graph,b,settings,true)
      close(result.direct,start[b])
      const {counts}=result
      assert.equal(Object.values(counts).reduce((a,b)=>a+b),192)
      assert.deepEqual([counts.ambiguous,counts.far,counts.unreachable],[104,17,1])
      for(const row of result.rows){
        if(row.site.status!=='unique'){
          assert.equal(row.status,row.site.status)
          assert.equal(row.seconds,undefined)
          continue
        }
        const {from,to,forward,backward,meters}=graph.inspect(row.site.first.edge,settings)
        const options=[]
        if(forward.kmh)options.push(start[from]+end[to]+meters*3.6/forward.kmh)
        if(backward.kmh)options.push(start[to]+end[from]+meters*3.6/backward.kmh)
        close(row.seconds,Math.min(...options))
        assert.ok(row.seconds+1e-7>=result.direct)
      }
    }
    for(const row of rows)if(row.site.status==='unique')assert.ok(row.seconds+1e-7>=row.old.seconds)
    assert.equal(after.counts.within-before.counts.within,gained-lost)
    close(fixed.ceiling,before.direct+120)
    assert.ok(fixed.within<=before.counts.within)
    assert.ok(fixed.within<=after.counts.within)
    assert.equal(fixed.within,rows.filter(r=>r.extra+after.direct-before.direct<=120+1e-7).length)
  }
}
console.log('PASS: geometry, attribution, directional reachability, four closures, four caps, 32 distance arrays.')
