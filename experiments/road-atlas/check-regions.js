'use strict'
const fs=require('node:fs')
const path=require('node:path')
const assert=require('node:assert/strict')
const makeGraph=require('./graph')
const {freiburgModel,baselInventory,freiburgPairs}=require('./regions')
const read=name=>JSON.parse(fs.readFileSync(path.join(__dirname,name+'.js'),'utf8').trim()
  .replace(/^const [a-z]+ = /,'').replace(/;$/,''))
const de=read('freiburg'), ch=read('basel')
const model=freiburgModel(de,makeGraph), swiss=baselInventory(ch)
const close=(a,b)=>assert.ok(a===b||Math.abs(a-b)<1e-7,a+' vs '+b)
assert.deepEqual([de.wayCount,de.nodes.length,de.edges.length],[948,890,1004])
assert.equal(new Set(de.edges.map(e=>e[2])).size,de.wayCount)
assert.equal(ch.ways.length,379)
assert.equal(new Set(ch.ways.map(w=>w[0])).size,379)
assert.deepEqual(swiss.counts,{20:49,30:144,50:156,unknown:30})
assert.equal(swiss.rows.filter(row=>row.raw===null).length,30)
assert(swiss.rows.every(row=>row.condition===null && row.direction===null))
assert.equal(swiss.run,undefined)
assert.equal(ch.source.snapshot,null)
assert.equal(ch.source.pbf,'switzerland-latest.osm.pbf')
assert.equal(de.source.pbf,'baden-wuerttemberg-260913.osm.pbf')
assert.throws(()=>freiburgModel(ch,makeGraph))
assert.throws(()=>baselInventory(de))
assert.throws(()=>baselInventory({...ch,source:{...ch.source,snapshot:'2026-09-13'}}))
assert.throws(()=>freiburgModel({...de,source:{...de.source,sha256:ch.source.sha256}},makeGraph))
for (const [region,paths] of [[de,model.paths],[ch,swiss.paths]]){
  assert.match(region.source.attribution,/OpenStreetMap contributors · ODbL 1.0/)
  const [west,east,south,north]=region.source.bounds
  const [lon,lat,dx,dy]=region.source.grid
  for (const p of paths){
    assert(p.length>=2)
    for (const [x,y] of p){
      const a=(lon+x/dx)/1e7, b=(lat-y/dy)/1e7
      assert(west<a && a<east && south<b && b<north)
    }
  }
}

// Independent evaluator covering the three literal clauses in the DE projection.
// Unsupported raw text has no assigned active state, even in the numeric fallback run.
function readDirection(edge,dir,{hour,weekday}){
  const speed=edge[5+dir], raw=edge[7]['maxspeed:conditional']
  if (speed<0) return {status:'blocked',kmh:null,active:null}
  const defaultValue=speed||(edge[4]==='living_street'?7:30)
  let active=null
  if (raw==='30 @ (22:00-06:00)') active=hour>=22 || hour<6
  else if (raw==='30 @ (Mo-Fr 07:00-18:00)') active=weekday && hour>=7 && hour<18
  else if (raw!==undefined) {
    assert.equal(raw,'30 @ (00:00-06:00,22:00-24:00)')
    return {status:'unknown',kmh:defaultValue,active:null}
  }
  return {status:speed||active?'value':'missing',kmh:active?30:defaultValue,active}
}

function arcs(settings){
  const adj=de.nodes.map(()=>[])
  for(const [i,e] of de.edges.entries()) for(const dir of [0,1]){
    const d=readDirection(e,dir,settings)
    if(d.kmh!==null)adj[e[dir]].push({...d,edge:i,to:e[1-dir],time:e[8]*3.6/d.kmh})
  }
  return adj
}

function verify(adj,from,to,route,strict){
  const best=de.nodes.map(()=>Infinity), queue=[from]
  best[from]=0
  for(let i=0;i<queue.length;i++){
    const u=queue[i]
    for(const arc of adj[u]){
      if(strict&&arc.status!=='value') continue
      const t=best[u]+arc.time
      if(t<best[arc.to]){best[arc.to]=t;queue.push(arc.to)}
    }
  }
  close(best[to],route?.seconds??Infinity)
  if(!route)return
  let cursor=from,seconds=0,meters=0
  for(const s of route.steps){
    assert.equal(s.from,cursor)
    const a=adj[cursor].find(a=>a.edge===s.edge&&a.to===s.to)
    assert(a && (!strict||a.status==='value'))
    assert.equal(a.kmh,s.kmh)
    seconds+=a.time
    meters+=de.edges[s.edge][8]
    cursor=a.to
  }
  assert.equal(cursor,to)
  close(seconds,route.seconds)
  close(meters,route.meters)
}

const initial=JSON.stringify(de)
let checks=0, directions=0
for(const weekday of [true,false])for(const minutes of [359,360,419,420,720,1079,1080,1319,1320,1380]){
  const settings={hour:Math.floor(minutes/60),minute:minutes%60,weekday,wet:false}
  const adj=arcs(settings)
  for(const [pair,[from,to]] of freiburgPairs.entries()){
    const r=model.run(pair,settings)
    if(pair===0){
      assert.deepEqual([r.counts.value,r.counts.unknown,r.counts.missing,r.counts.blocked],[1228,114,51,615])
      for(const [i,s] of r.sections.entries())for(const [dir,d] of [s.forward,s.backward].entries()){
        const test=readDirection(de.edges[i],dir,settings)
        assert.equal(model.quality(d),test.status)
        if(!d.allowed)continue
        assert.equal(d.kmh,test.kmh)
        assert.equal(d.rule.active,test.active)
        directions++
      }
    }
    verify(adj,from,to,r.fallback,false)
    verify(adj,from,to,r.strict,true)
    checks+=2
  }
}
assert.equal(JSON.stringify(de),initial)
const day={hour:12,minute:0,weekday:true,wet:false}
const first=model.run(0,day)
close(first.fallback.seconds,82.3224)
close(first.strict.seconds,158.652)
assert.deepEqual(first.exceptions,{unknown:2,missing:0})
assert.equal(model.run(2,day).strict,null)
assert.deepEqual(model.run(3,day).exceptions,{unknown:0,missing:1})
close(model.run(1,{...day,hour:22}).strict.seconds,193.0824)
close(model.run(1,{...day,hour:21,minute:59}).strict.seconds,167.3472)
close(model.run(3,{...day,weekday:false}).strict.seconds,42.876)

// Synthetic directional counterexample. An unsupported turn of phrase on just
// one direction excludes that direction without masking the opposite value.
const synthetic=makeGraph({nodes:[[0,0],[1,0]],edges:[
  [0,1,1,'Fixture','secondary',50,50,{'maxspeed:forward:conditional':'30 @ hazmat'},100,[]]
]}).inspect(0,day)
assert.equal(model.quality(synthetic.forward),'unknown')
assert.equal(model.quality(synthetic.backward),'value')
assert.equal(synthetic.forward.rule.active,null)
console.log(checks,'independent route checks,',directions,'permitted direction checks, 379 Swiss ways, schema and attribution checks passed')
