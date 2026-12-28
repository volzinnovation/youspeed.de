'use strict'
const assert=require('node:assert/strict')
const {spawnSync}=require('node:child_process')
const {createStagger}=require('./queue-stagger')
const {enumerate}=require('./path-reference')
const data=JSON.parse(require('node:fs').readFileSync(require.resolve('./karlsruhe.js'),'utf8')
  .trim().replace(/^const region = /,'').replace(/;$/,''))
const {simulate}=require('./departures').experiment(data)
const {alternatives,base}=require('./failures').failureStudy(data)
const run=createStagger()
const policies=['fifo','short','unknown','upperOnly']
const near=(x,y)=>assert.ok(Number.isFinite(x)&&Math.abs(x-y)<1e-7,x+' vs '+y)
const compare=(x,y)=>y===Infinity?assert.equal(x,null):near(x,y)
const cmd=(...args)=>spawnSync(process.execPath,[require.resolve('./queue-stagger'),...args],{encoding:'utf8'})

// Check the reported approach and each terminal exit against the raw
// directed roads with the independent whole-second integrator.
function follow(edges,node,end,clock,offset) {
  let meters=0,time=offset
  for(const id of edges) {
    const row=data.edges[id],dir=+(row[0]!==node)
    assert.equal(row[dir],node)
    const raw={nodes:[data.nodes[row[0]],data.nodes[row[1]]],edges:[[0,1,...row.slice(2)]]}
    const legs=enumerate(raw,dir,1-dir,clock,time)
    assert.equal(legs.length,1)
    meters+=legs[0].meters
    time+=legs[0].seconds
    node=row[1-dir]
  }
  assert.equal(node,end)
  return {time,meters}
}

let trials=0,exits=0
function replay(t,wait) {
  const closures=t.road==='open'?[]:[4818690]
  const stage=wait?t.later:t.now,sites=wait?(t.onlyB?'B':'ABC'):(t.onlyB?'':'AC')
  const bounds={A:t.aLimit,B:t.bLimit,C:0}
  const cache=new Map(),table={}
  for(const x of sites) for(const y of sites) {
    const pair=x+y,entry=stage[pair],same=x===y
    const cars=[x,y].map((id,i)=>{
      const start=78480+(wait?t.delay:0)+Math.max(0,i?t.gap:-t.gap)
      const clock={start,day:0,wet:false,flip:null,closedWays:new Set(closures)}
      const {stop}=alternatives.find(a=>a.id===id)
      const inbound=follow(entry.approaches[i],2644,stop.node,clock,0)
      const dock=start+inbound.time+30
      const service=(18-9*i+(inbound.meters+80)/5000)*3600/(id==='A'?140:150)
      near(entry.docks[i],dock)
      near(entry.ageAtDock[i],dock-78480-(id==='B'?t.delay:0))
      near(entry.service[i],service)
      assert.ok(entry.ageAtDock[i]<=900)
      function arrival(plug) {
        const queueSeconds=plug-dock,key=[id,i,queueSeconds].join('/')
        if(!cache.has(key)) {
          const trip=simulate({...base,start,stop,closures,initialKWh:30+9*i,queueSeconds})
          assert.equal(trip.status,'modeled')
          cache.set(key,trip.arrival)
        }
        return cache.get(key)
      }
      return {dock,service,stop,clock,arrival}
    })
    // Exhaust all integer backlogs, without assuming that a larger
    // backlog always means a later arrival for a particular car.
    const all=[]
    for(let a=0;a<=bounds[x];a++) for(let b=same?a:0;b<=(same?a:bounds[y]);b++) {
      const queue=[a,b]
      const clear=Math.min(...cars.map(c=>c.dock))+a
      const ready=[0,1].filter(i=>cars[i].dock<=clear+1e-8)
      for(const i of same?ready:[null]) {
        const j=1-i
        const started=cars.map((c,k)=>c.dock+queue[k])
        if(same) {
          started[i]=Math.max(cars[i].dock,clear)
          started[j]=Math.max(cars[j].dock,started[i]+cars[i].service)
        }
        const arrival=cars.map((c,k)=>c.arrival(started[k]))
        const fifo=!same||cars[i].dock<=cars[j].dock+1e-8
        const short=!same||ready.every(k=>cars[k].service>=cars[i].service)
        const rules={fifo,short,unknown:true,upperOnly:short&&a===bounds[x]&&b===bounds[y]}
        all.push({rules,first:same?i+1:null,started,arrival,queue})
        trials++
      }
    }
    const result=table[pair]={}
    for(const policy of policies) {
      const rows=all.filter(w=>w.rules[policy])
      const expected=new Map(rows.map(w=>[w.first,w]))
      const actual=entry.worlds.filter(w=>w.rules.includes(policy))
      assert.equal(actual.length,expected.size)
      for(const w of actual) {
        const edge=expected.get(w.first)
        assert.deepEqual(w.queue,edge.queue)
        for(const [k,c] of cars.entries()) {
          near(w.started[k],edge.started[k])
          near(w.released[k],edge.started[k]+c.service)
          const exit=follow(w.exits[k],c.stop.node,6256,c.clock,w.released[k]+30-c.clock.start)
          near(w.arrival[k],c.clock.start+exit.time)
          near(w.arrival[k],edge.arrival[k])
          near(w.margin[k],t.deadlines[k]-edge.arrival[k])
          exits++
        }
        assert.equal(w.covered,edge.arrival.every((n,i)=>n<=t.deadlines[i]))
        expected.delete(w.first)
      }
      const latest=[0,1].map(i=>Math.max(...rows.map(w=>w.arrival[i])))
      const cost=Math.max(...rows.map(w=>w.arrival[0]+w.arrival[1]))
      if(latest.every((n,i)=>n<=t.deadlines[i])) result[policy]={pair,cost,latest}
    }
  }
  assert.deepEqual(Object.keys(stage),Object.keys(table))
  return table
}

function audit(t) {
  const now=replay(t,false),later=replay(t,true)
  const answers={now:'',none:'',first:'1',second:'2',both:'12'}
  for(const policy of policies) {
    function pick(name,protect) {
      const options=Object.values(name==='now'?now:later).map(x=>x[policy]).filter(Boolean)
      return options.filter(o=>[...o.pair].every((id,i)=>id!=='B'||answers[name].includes(i+1))&&
        (!protect||o.latest.every((a,i)=>a<=protect[i]))).sort((a,b)=>a.cost-b.cost)[0]
    }
    for(const key of Object.keys(answers)) assert.equal(t.cases[key][policy],pick(key)?.pair??null)
    const before=pick('now'),leave=before?.cost??Infinity
    for(const [name,events] of Object.entries({one:['first','second'],both:['both'],
                                              uncertain:['none','first','second','both']})) {
      const d=t.decisions[policy][name]
      const after=events.map(key=>pick(key))
      const wait=Math.max(...after.map(o=>o?.cost??Infinity))
      compare(d.leave,leave)
      compare(d.wait,wait)
      assert.equal(d.choice,wait<leave?'wait':before?'now':null)
      if(!Number.isFinite(leave+wait)) assert.equal(d.protection,null)
      else {
        const best=events.map(key=>pick(key,before.latest))
        const safe=Math.max(...best.map(o=>o?.cost??Infinity))
        compare(d.protection.safe,safe)
        assert.equal(d.protection.choice,safe<leave?'wait':'now')
        assert.deepEqual(d.protection.plans,best.map(o=>o?.pair??null))
        for(const i of [0,1]) {
          near(d.protection.personal[i],before.latest[i])
          near(d.protection.change[i],Math.max(...after.map(o=>o.latest[i]))-before.latest[i])
        }
      }
    }
  }
}

const cases=JSON.parse(cmd('--json').stdout)
assert.equal(cases.length,6)
for(const t of cases) audit(t)
const [unsafe,tight,reversed,spaced,wide,narrow]=cases
assert.deepEqual(unsafe.cases.both,{fifo:null,short:null,unknown:null,upperOnly:'BB'})
const [q5,q6]=unsafe.later.BB.worlds.filter(w=>w.rules.includes('short'))
near(q5.margin[1],-167.53504)
near(q6.margin[0],0.46496)
assert.equal(tight.cases.both.short,'BB')
assert.equal(tight.cases.both.unknown,null)
assert.equal(reversed.cases.both.fifo,'BB')
assert.equal(reversed.cases.both.unknown,null)
assert.equal(spaced.cases.both.unknown,'BB')
assert.equal(wide.decisions.unknown.both.protection.choice,'wait')
assert.equal(narrow.decisions.unknown.both.choice,'wait')
assert.equal(narrow.decisions.unknown.both.protection.choice,'now')
near(narrow.decisions.unknown.both.protection.change[0],-26.69008)
near(narrow.decisions.unknown.both.protection.change[1],23)

const input={road:'open',delay:23,gap:6,bLimit:6,firstDue:59,secondDue:60}
for(const aLimit of [64,65]) {
  const t=run({...input,aLimit})
  audit(t)
  assert.equal(t.decisions.unknown.both.protection.choice,aLimit===65?'wait':'now')
}
for(const road of ['open','closed','unknown']) {
  for(const [gap,delay,bLimit,aLimit] of [[0,0,0,0],[1,23,4,0],[-1,120,0,2],[120,120,120,6],[-120,0,119,1]]) {
    audit(run({...input,road,gap,delay,bLimit,aLimit,firstDue:480,secondDue:500}))
  }
}

for(let gap=-120;gap<=120;gap++) {
  const t=run({...input,gap,onlyB:true,firstDue:229})
  for(const [rule,last] of Object.entries({fifo:-1,short:0,unknown:-7,upperOnly:6})) {
    assert.equal(t.cases.both[rule],gap<=last?'BB':null)
    assert.equal(t.decisions[rule].one.choice,null)
  }
}
for(const gap of [-121,121,1.5,true,'0',NaN]) assert.throws(()=>run({...input,gap}),RangeError)
for(const invalid of [{firstDue:-1},{secondDue:901},{onlyB:1},{gapSeconds:6},{delay:121},{road:'clear'}])
  assert.throws(()=>run({...input,...invalid}),RangeError)
assert.match(cmd('--nur-b','offen','23','6','6','229','60').stdout,/Höchstwert gerechnet ergäbe sich BB/)
assert.match(cmd('--probe','offen','23','6','6','59','60','33').stdout,/-26,690 s \/ \+23,000 s/)
for(const nums of [['23','-0','6','59','60'],['23','121','6','59','60'],['23','-1','6','59']]) {
  const result=cmd('--probe','offen',...nums)
  assert.equal(result.status,2)
  assert.equal(result.stdout,'')
}
console.log('PASS: '+trials+' backlog and order trials, '+exits+' exit checks, 241 start offsets and CLI controls')
