'use strict'
const fs=require('node:fs')
const path=require('node:path')
const assert=require('node:assert/strict')
const makeGraph=require('./graph')
const {timedNetwork,journeyPairs}=require('./journey')
const data=JSON.parse(fs.readFileSync(path.join(__dirname,'karlsruhe.js'),'utf8').trim()
  .replace(/^const region = /,'').replace(/;$/,''))
const initial=JSON.stringify(data)
const close=(a,b)=>assert(a===b||Math.abs(a-b)<1e-7,a+' vs '+b)
const night='30 @ (22:00-06:00)',school='30 @ (Mo-Fr 07:00-17:00)'
const midnight='30 @ (Mo-Fr 00:00-01:00)'
const unresolved='30 @ (hgv AND maxweight>7.5)'
const clock={day:0,start:22*3600-8,wet:false,flip:null,strict:false}

// Independent reference. Build directed arcs from raw rows and use a literal
// evaluator for every supported clause in these samples. No graph inspector,
// parsed rule, event list, speed or path from the experiment is used here.
function reference(data){
  const adj=data.nodes.map(()=>[])
  for(const [index,e] of data.edges.entries())for(const dir of [0,1]){
    if(e[5+dir]<0)continue
    const raw=e[7][dir?'maxspeed:backward:conditional':'maxspeed:forward:conditional']||e[7]['maxspeed:conditional']
    adj[e[dir]].push({index,raw,to:e[1-dir],base:e[5+dir],length:e[8],living:e[4]==='living_street'})
  }
  function speed(a,t,o){
    const sec=o.start+Math.floor(t+1e-9)
    const minute=Math.floor(sec/60)%1440
    const weekday=(o.day+Math.floor(sec/86400))%7<5
    const wet=o.flip!==null && t+1e-9>=o.flip?!o.wet:o.wet
    const fallback=a.base||(a.living?7:30)
    switch(a.raw){
      case undefined: return fallback
      case '50 @ wet': return wet?50:fallback
      case '100 @ wet': return wet?100:fallback
      case school: return weekday && minute>=420 && minute<1020?30:fallback
      case '30 @ (Mo-Fr 07:00-18:00)': return weekday && minute>=420 && minute<1080?30:fallback
      case '30 @ (Mo-Fr 07:00-15:00)': return weekday && minute>=420 && minute<900?30:fallback
      case midnight: return weekday && minute<60?30:fallback
      case night: return minute>=1320||minute<360?30:fallback
      case unresolved: return fallback
      default: throw Error('New literal requires review '+a.raw)
    }
  }
  function arrival(a,t,o,fixed){
    if(o.strict&&(!a.base||a.raw===unresolved))return Infinity
    if(fixed)return t+a.length*3.6/speed(a,0,o)
    // All supported changes fall on whole seconds. Integrate in one-second
    // bins with exact fractional first/last bins, even on a narrow edge.
    let m=a.length
    for(;;){
      const v=speed(a,t,o)/3.6
      const next=Math.floor(t+1e-9)+1
      if(m<=(next-t)*v+1e-10)return t+m/v
      m-=(next-t)*v
      t=next
    }
  }
  // Exhaust every simple directed path for small synthetic graphs.
  function enumerate(u,to,o,fixed,t=0,visited=new Set()){
    if(u===to)return t
    let best=Infinity
    visited.add(u)
    for(const a of adj[u])if(!visited.has(a.to)){
      const at=arrival(a,t,o,fixed)
      if(Number.isFinite(at))best=Math.min(best,enumerate(a.to,to,o,fixed,at,visited))
    }
    visited.delete(u)
    return best
  }
  // Independent earliest-arrival search for the full graph, settling one
  // minimum label at a time instead of using the experiment's FIFO queue.
  function earliest(from,to,o,fixed){
    const open=new Map([[from,0]]),closed=new Set()
    while(open.size){
      let min=Infinity,u
      for(const [x,t] of open)if(t<min){u=x;min=t}
      if(u===to)return min
      open.delete(u);closed.add(u)
      for(const a of adj[u])if(!closed.has(a.to)){
        const end=arrival(a,min,o,fixed)
        if(end<(open.get(a.to)??Infinity))open.set(a.to,end)
      }
    }
    return Infinity
  }
  function verify(route,from,to,o,fixed){
    let u=from,t=0,m=0
    for(const step of route.steps){
      assert.equal(step.arc.from,u)
      const a=adj[u].find(a=>a.index===step.arc.edge && a.to===step.arc.to)
      assert(a)
      close(step.enter,t)
      const end=arrival(a,t,o,fixed)
      let meters=0
      for(const p of step.parts){
        assert(p.meters>0&&p.exit>p.enter)
        close(p.enter,t)
        assert.equal(p.kmh,speed(a,fixed?0:p.enter,o))
        assert.equal(p.kmh,speed(a,fixed?0:p.exit-1e-7,o))
        close((p.exit-p.enter)*p.kmh/3.6,p.meters)
        meters+=p.meters
        t=p.exit
      }
      close(t,end);close(step.exit,t);close(a.length,meters)
      m+=meters;u=a.to
    }
    assert.equal(u,to)
    close(t,route.seconds);close(m,route.meters)
  }
  return {enumerate,earliest,verify}
}

let small=0,real=0
function suite(data,synthetic){
  const net=timedNetwork(data,makeGraph),ref=reference(data)
  return (from,to,override)=>{
    const o={...clock,...override}
    const {fixed,same,timed}=net.compare(from,to,o)
    for(const [route,hold] of [[fixed,true],[timed,false]]){
      const arrival=(synthetic?ref.enumerate:ref.earliest)(from,to,o,hold)
      close(route?.seconds??Infinity,arrival)
      if(route)ref.verify(route,from,to,o,hold)
      if(synthetic)small++
      else real++
    }
    if(!fixed)assert.deepEqual([same,timed],[null,null])
    else{
      assert.deepEqual(fixed.steps.map(s=>s.arc.edge),same.steps.map(s=>s.arc.edge))
      ref.verify(same,from,to,o,false)
      assert(timed.seconds<=same.seconds+1e-7)
    }
    return {fixed,same,timed}
  }
}

const run=suite(data,false)
const old=makeGraph(data)
const expected=[
  [63.6408,85.3746666667,73.5906666667],
  [78.924,71.0696,66.8408],
  [11.3904,16.3173333333,16.3173333333],
  [18.021,20.0252,20.0252],
  [34.476,23.8856,23.8856],
  [9.7308,9.7308,9.7308]
]
for(const [i,pair] of journeyPairs.entries()){
  const {from,to}=pair
  const {fixed,same,timed}=run(from,to,pair)
  for(const [j,r] of [fixed,same,timed].entries())close(r.seconds,expected[i][j])
  close(fixed.seconds,old.route(from,to,{hour:Math.floor(pair.start/3600),minute:Math.floor(pair.start/60)%60,
    wet:false,weekday:true}).seconds)
  const split=timed.steps.find(s=>s.parts.length===2)
  if(i<5)close(split.parts[0].exit,i===2?4:8)
  if(i===0){
    assert.equal(split.arc.edge,4578)
    close(split.parts[0].meters,56.511111111111)
    close(split.parts[1].meters,57.888888888889)
    close(same.seconds-timed.seconds,11.784)
  }
  if(i===2)assert.equal(timed.steps[0].arc.rule.kind,'none')
  if(i===4)assert.deepEqual(split.parts.map(p=>p.evidence),['assumed','wet'])
  if(i===5)assert(timed.steps.every(s=>s.parts[0].active===null&&s.parts[0].evidence==='unresolved'))
  assert.equal(!!run(from,to,{...pair,strict:true}).timed,i<4)
  for(const day of [0,5])for(const start of [0,21599,21600,25199,25200,61199,61200,79199,79200,86399]){
    run(from,to,{day,start,wet:true,flip:8})
  }
}
assert.equal(JSON.stringify(data),initial)

// Small directed graph with asymmetric clauses, competing paths, a cycle,
// simultaneous changes, missing base values and a disconnected node.
const edge=(u,v,length,base,condition={},back=-1)=>[u,v,100+u,'test','secondary',base,back,condition,length,[]]
const cond=raw=>({'maxspeed:conditional':raw})
const fixture={nodes:Array.from({length:6},(_,i)=>[i,i]),edges:[
  edge(0,1,100,60,{'maxspeed:forward:conditional':night,'maxspeed:backward:conditional':school},40),
  edge(1,2,130,50,cond('100 @ wet'),50),edge(2,4,210,60,cond(midnight),60),
  edge(0,3,200,40,cond(school),40),edge(3,4,190,50,cond(night),50),
  edge(2,3,28,0,cond('50 @ wet')),edge(1,3,150,30,cond(unresolved),30)
]}
const test=suite(fixture,true)
for(const start of [0,21595,21600,25198,25200,61199,61200,79194,79200,86398]){
  for(const day of [0,4,6])for(const wet of [true,false])for(const strict of [true,false]){
    for(const [u,v] of [[0,4],[4,0],[1,3],[2,4]])test(u,v,{start,day,wet,flip:5,strict})
  }
}
test(0,5,clock)
assert.equal(test(0,0,clock).timed.seconds,0)
const one=(length,condition)=>suite({nodes:[[],[]],edges:[edge(0,1,length,60,cond(condition))]},true)
const sunday=one(100,midnight)(0,1,{start:86398,day:6})
close(sunday.timed.seconds,10)
assert.equal(sunday.timed.steps[0].parts[1].enter,2)
close(one(100,midnight)(0,1,{start:86398,day:4}).timed.seconds,6)
assert.equal(one(100,night)(0,1,{start:79194}).timed.steps[0].parts.length,1)
assert.equal(one(100,night)(0,1,{start:86398}).timed.steps[0].parts.length,1)
const long=one(95000,midnight)(0,1,{start:86300,day:6})
assert.equal(long.timed.steps[0].parts.length,3)
const seg=one(500,night)
let previous=-1
for(let start=21550;start<=21610;start++){
  const arrival=start+seg(0,1,{start}).timed.seconds
  assert(arrival>previous);previous=arrival
}
for(const bad of [{start:-1},{start:86400},{start:1.5},{day:7},{wet:'true'},{flip:0},{flip:NaN}]){
  assert.throws(()=>test(0,1,bad),RangeError)
}
assert.throws(()=>test(-1,4,clock),RangeError)
assert.throws(()=>timedNetwork({nodes:[[],[]],edges:[edge(0,1,0,30)]},makeGraph))
console.log(real,'Karlsruhe solver checks,',small,'exhaustive small-graph checks, replay, boundaries, FIFO and missing values passed')
