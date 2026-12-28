'use strict'
const assert=require('node:assert/strict')
const {spawnSync}=require('node:child_process')
const {createShared}=require('./queue-shared')
const {enumerate}=require('./path-reference')
const data=JSON.parse(require('node:fs').readFileSync(require.resolve('./karlsruhe.js'),'utf8')
  .trim().replace(/^const region = /,'').replace(/;$/,''))
const {alternatives}=require('./failures').failureStudy(data)
const compare=createShared()
const near=(x,y)=>assert.ok(Math.abs(x-y)<1e-7,x+' vs '+y)

// Traverse each road section using the reference's independent whole-second
// integrator. The split between approach, plug occupancy and exit matters.
function follow(path,from,to,clock,offset) {
  let time=offset,meters=0,node=from
  for(const id of path) {
    const edge=data.edges[id]
    const dir=+(edge[0]!==node)
    assert.equal(edge[dir],node)
    const raw={nodes:[data.nodes[edge[0]],data.nodes[edge[1]]],edges:[[0,1,...edge.slice(2)]]}
    const legs=enumerate(raw,dir,1-dir,clock,time)
    assert.equal(legs.length,1)
    meters+=legs[0].meters
    time+=legs[0].seconds
    node=edge[1-dir]
  }
  assert.equal(node,to)
  return {time,meters}
}

let exits=0,pairs=0
function reference(t,waiting) {
  const block=t.road==='open'?0:4,delay=waiting?t.delay:0
  const clock={start:78480+delay,day:0,wet:false,flip:null,closedWays:new Set(block?[4818690]:[])}
  const stops=waiting?t.later:t.now,sites={}
  for(const [i,name] of [...'ABC'].entries()) {
    if(t.onlyB&&name!=='B') continue
    const node=[324,2713,5026][i]
    const original=alternatives[i].outcomes
    const inbound=follow(original[block].inbound.sections,2644,node,clock,0)
    const dock=inbound.time+30
    const age=(name==='B'?(waiting?0:776):delay)+dock
    if(age>900) continue
    const stop=stops[name]
    const queue=[t.aLimit,t.bLimit,0][i]
    const service=(18+(inbound.meters+80)/5000)*3600/[140,150,150][i]
    near(stop.ageAtDock,age)
    near(stop.service,service)
    assert.equal(stop.externalQueue,queue)
    const arrivals=new Map()
    function arrival(release) {
      if(!arrivals.has(release)) {
        // Also check each old A3 exit in case the reported route is dominated.
        const paths=[stop.aloneExit,stop.behindExit,...[block,block+[2,1,8][i]].map(
          j=>original[j].outbound.sections)]
        const times=paths.map(edges=>clock.start+follow(edges,node,6256,clock,release+30).time)
        arrivals.set(release,Math.min(...times))
      }
      return arrivals.get(release)
    }
    const available=dock+queue
    for(const [count,reported,path] of [[1,stop.alone,stop.aloneExit],[2,stop.behind,stop.behindExit]]) {
      const release=available+count*service
      near(reported,clock.start+follow(path,node,6256,clock,release+30).time)
      near(reported,arrival(release))
      exits++
    }
    sites[name]={available,service,arrival}
  }
  assert.deepEqual(Object.keys(stops),Object.keys(sites))
  return sites
}

function audit(t) {
  const now=reference(t,false),later=reference(t,true)
  const totals={}
  for(const [name,recipients] of Object.entries({now:'',none:'',first:'1',second:'2',both:'12'})) {
    const sites=name==='now'?now:later
    const row=t.cases[name],valid=[],costs={independent:[],ifFirst:[],ifSecond:[],shared:[]}
    for(const a of Object.keys(sites)) for(const b of Object.keys(sites)) {
      if((a==='B'&&!recipients.includes('1'))||(b==='B'&&!recipients.includes('2'))) continue
      const plan=a+b
      valid.push(plan)
      const option=row.options[plan],actual=[]
      for(const [mode,order,key] of [['separate',[0,1],'independent'],['first',[0,1],'ifFirst'],
                                    ['second',[1,0],'ifSecond']]) {
        const free={},arrivals=[]
        for(const rider of order) {
          const site=sites[plan[rider]],plug=mode==='separate'?rider:plan[rider]
          free[plug]=Math.max(free[plug]??0,site.available)+site.service
          arrivals[rider]=site.arrival(free[plug])
        }
        const covered=arrivals.every((x,i)=>x<=t.deadlines[i])
        for(let i=0;i<2;i++) {
          near(option[mode].arrival[i],arrivals[i])
          near(option[mode].margin[i],t.deadlines[i]-arrivals[i])
        }
        assert.equal(option[mode].covered,covered)
        const sum=arrivals[0]+arrivals[1]
        if(covered) costs[key].push({plan,sum})
        if(mode!=='separate') actual.push({sum,covered})
        pairs++
      }
      const worst=Math.max(...actual.map(r=>r.sum))
      near(option.worstTotal,worst)
      const robust=actual.every(r=>r.covered)
      assert.equal(option.bothOrders,robust)
      if(robust) costs.shared.push({plan,sum:worst})
    }
    assert.deepEqual(Object.keys(row.options),valid)
    for(const [key,list] of Object.entries(costs)) {
      const best=list.sort((x,y)=>x.sum-y.sum)[0]
      assert.equal(row[key],best?.plan??null)
      if(key==='shared') totals[name]=best?.sum??Infinity
    }
  }
  for(const [key,events] of Object.entries({uncertain:['none','first','second','both'],
                                           one:['first','second'],both:['both']})) {
    const wait=Math.max(...events.map(e=>totals[e]))
    const choice=wait<totals.now?'wait':Number.isFinite(totals.now)?'now':null
    const decision=t.decisions[key]
    assert.equal(decision.choice,choice)
    for(const [amount,limit] of [[decision.wait,wait],[decision.now,totals.now]])
      if(Number.isFinite(limit)) near(amount,limit)
      else assert.equal(amount,null)
  }
}

const run=(...args)=>spawnSync(process.execPath,[require.resolve('./queue-shared'),...args],{encoding:'utf8'})
const examples=JSON.parse(run('--json').stdout)
assert.equal(examples.length,7)
for(const example of examples) audit(example)
const [early,late,timeout,better,tooTight,ordered,flexible]=examples
assert.equal(early.decisions.one.choice,'wait')
assert.equal(late.decisions.one.choice,null)
assert.equal(late.cases.now.independent,'CC')
assert.equal(late.cases.now.shared,null)
assert.equal(late.cases.first.shared,'BC')
assert.equal(late.cases.second.shared,null)
assert.equal(late.cases.both.independent,'BB')
assert.equal(late.cases.both.shared,'BC')
assert.equal(timeout.cases.both.shared,null)
assert.equal(better.cases.now.shared,'AC')
assert.equal(better.decisions.one.choice,'wait')
assert.equal(better.decisions.uncertain.choice,'now')
near(better.decisions.one.now-better.decisions.one.wait,3.69008)
// Keep the original AC assignment but let A be empty at the earlier
// dock time. This realization is allowed by the same 33 s upper bound.
const emptyA=compare('open',23,6,59,60,0)
const actualNow=emptyA.cases.now.options.AC.first.arrival
near(actualNow[0]+actualNow[1]-better.decisions.one.wait,-29.30992)
const weaker=compare('open',23,6,59,60,34)
audit(weaker)
assert.equal(weaker.decisions.one.choice,'now')
assert.equal(weaker.decisions.both.choice,'wait')
assert.equal(weaker.cases.second.shared,null)
assert.notDeepEqual(late.now.C.aloneExit,late.now.C.behindExit)
near(late.now.C.behind-late.now.C.alone-late.now.C.service,11.496)
assert.equal(tooTight.cases.both.ifFirst,null)
assert.equal(ordered.cases.both.ifFirst,'BB')
assert.equal(ordered.cases.both.ifSecond,null)
assert.equal(ordered.cases.both.shared,null)
assert.equal(flexible.cases.both.shared,'BB')
assert.equal(flexible.decisions.one.choice,null)

for(const road of ['open','closed','unknown']) {
  for(const args of [[0,0,120,120,0],[24,120,480,600,0],[23,6,445,59,120,true],[120,120,900,900,120]])
    audit(compare(road,...args))
}
// A fixed six-second queue at B with equal deadlines. A one-second
// shift passes the 22:07:25 deadline between origin delays 23 and 24.
for(let delay=0;delay<=120;delay++) {
  const t=compare('open',delay,6,445,445,120,true)
  assert.equal(t.cases.both.shared,delay<=23?'BB':null)
  assert.equal(t.cases.both.independent,'BB')
  assert.equal(t.cases.first.shared,null)
  assert.equal(t.cases.second.shared,null)
  assert.equal(t.decisions.both.choice,delay<=23?'wait':null)
}
for(const bad of [-1,901,true,0.5,NaN,'59']) {
  assert.throws(()=>compare('open',23,6,bad,60),RangeError)
  assert.throws(()=>compare('open',23,6,59,bad),RangeError)
}
assert.throws(()=>compare('open',23,6,59,60,120,'false'),RangeError)
assert.match(run('--nur-b','offen','23','6','59','445').stdout,/Nur Fahrt 1 zuerst/)
assert.match(run('--probe','offen','23','6','59','60').stdout,/Beide Antworten · BB · BC/)
for(const args of [['--nur-b','offen','23','6','59','445','33'],['--probe','offen','23','6','59',''],
  ['--probe','open','23','6','59','60'],['--probe','offen','23','121','59','60']]) {
  const bad=run(...args)
  assert.equal(bad.status,2)
  assert.equal(bad.stdout,'')
}
console.log('PASS: '+pairs+' assignments and orders, '+exits+' exit replays, 121 delays and CLI controls')
