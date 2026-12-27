'use strict'
const assert=require('node:assert/strict')
const {spawnSync}=require('node:child_process')
const {createDesk}=require('./queue-call')
const {enumerate}=require('./path-reference')
const data=JSON.parse(require('node:fs').readFileSync(require.resolve('./karlsruhe.js'),'utf8')
  .trim().replace(/^const region = /,'').replace(/;$/,''))
const study=require('./failures').failureStudy(data)
const compare=createDesk()
const near=(x,y)=>assert.ok(Math.abs(x-y)<1e-7,x+' vs '+y)

// Replay a reported path one raw directed edge at a time with the
// independent second-step integrator. Also try both original A3 exits
// at the revised clock, to catch a dominated route or a frozen duration.
function traverse(sections,from,to,clock,offset=0) {
  let node=from,time=offset,meters=0
  for(const i of sections) {
    const e=data.edges[i]
    const dir=node===e[0]?0:1
    assert.equal(e[dir],node)
    const raw={nodes:[data.nodes[e[0]],data.nodes[e[1]]],edges:[[0,1,...e.slice(2)]]}
    const paths=enumerate(raw,dir,1-dir,clock,time)
    assert.equal(paths.length,1)
    meters+=paths[0].meters
    time+=paths[0].seconds
    node=e[1-dir]
  }
  assert.equal(node,to)
  return {time,meters}
}

let replays=0,bounds=0
function audit(trial) {
  const block=trial.road==='open'?0:4
  const clock={day:0,wet:false,flip:null,closedWays:new Set(block?[4818690]:[])}
  for(const step of [trial.now,trial.answered,trial.silent]) {
    clock.start=78480+(step===trial.now?0:trial.delay)
    assert.equal(step.start,clock.start)
    let best=null,when=Infinity
    for(const [i,row] of step.rows.entries()) {
      const stop=[324,2713,5026][i]
      const {outcomes}=study.alternatives[i]
      const approach=outcomes[block].inbound.sections
      const first=traverse(approach,2644,stop,clock)
      if(i===1&&step===trial.silent) {
        assert.deepEqual(row,{id:'B',reason:'missing'})
        continue
      }
      const age=i===1?(step===trial.now?776:0):clock.start-78480
      near(row.dockAge,age+first.time+30)
      if(row.dockAge>900) {
        assert.equal(row.reason,'expired')
        assert.equal(row.latest,undefined)
        continue
      }
      assert.deepEqual(row.approach,approach)
      const charge=(18+(first.meters+80)/5000)*3600/[140,150,150][i]
      near(row.chargeSeconds,charge)
      near(first.time,row.inboundSeconds)
      const limit=[trial.aLimit,trial.bLimit,0][i]
      assert.equal(row.limit,limit)
      const resume=first.time+60+charge
      const end=(sections,wait)=>clock.start+traverse(sections,stop,6256,clock,resume+wait).time
      const oldExits=[block,block+[2,1,8][i]].map(j=>outcomes[j].outbound.sections)
      const expected=wait=>Math.min(...oldExits.map(route=>end(route,wait)))
      const latest=expected(limit)
      near(row.earliest,expected(0))
      near(row.latest,latest)
      near(end(row.onward,limit),latest)
      near(row.margin,79260-latest)
      if(step===trial.answered) {
        let last=null
        for(let q=0;q<=120;q++) if(expected(q)<=79260) last=q
        assert.equal(row.maxQueue,last)
        bounds++
      }
      if(latest<=79260&&latest<when) {
        best='ABC'[i]
        when=latest
      }
      replays++
    }
    assert.equal(step.selected,best)
    if(best) near(step.latest,when)
    else assert.equal(step.latest,null)
  }
}

for(const road of ['open','closed','unknown']) {
  for(let d=0;d<=120;d++) {
    const t=compare(road,d,0)
    assert.equal(t.now.selected,'C')
    assert.equal(t.now.rows[1].reason,'expired')
    assert.equal(t.waitCovered,d<=(road==='open'?23:1))
    assert.equal(t.answered.selected,road==='open'?(d<=83?'B':null):(d<=1?'C':null))
    if([0,1,2,23,24,57,58,83,84,120].includes(d)) audit(t)
  }
}
for(let b=0;b<=120;b++) {
  const t=compare('open',24,b)
  assert.equal(t.answered.selected,b<=59?'B':null)
  assert.equal(t.silent.selected,null)
  assert.equal(t.waitCovered,false)
  if([0,59,60,120].includes(b)) audit(t)
}
const risky=compare('open',24,60)
near(risky.openAdvantageB,55.69008)
near(risky.now.rows[1].dockAge,900.9968)
near(risky.fallbackC.naiveMargin,3.492)
near(risky.fallbackC.actualMargin,-0.724)
assert.equal(risky.fallbackC.changedPath,true)
assert.deepEqual(risky.answered.rows.map(r=>r.maxQueue),[33,59,null])
assert.equal(risky.now.rows[2].maxQueue,23)
assert.equal(risky.now.rows[2].changes[0].section,4581)
assert.equal(risky.silent.rows[2].changes[0].section,4578)
const safer=compare('open',24,60,33)
audit(safer)
assert.equal(safer.silent.selected,'A')
assert.equal(safer.waitCovered,true)
assert.equal(compare('open',24,60,34).waitCovered,false)
assert.equal(compare('open',23,59).answered.selected,'B')
const narrow=compare('open',23,60).answered
assert.equal(narrow.selected,'C')
assert.equal(narrow.rows[1].reason,'alternative')
const closed=compare('closed',2,0),unknown=compare('unknown',2,0)
assert.deepEqual(unknown,{...closed,road:'unknown'})
near(unknown.fallbackC.naiveMargin,0.0472)
near(unknown.fallbackC.actualMargin,-1.286133333)
unknown.avoidedWays.length=0
assert.deepEqual(compare('unknown',2,0).avoidedWays,[4818690])
for(const invalid of [-1,121,1.1,null,'3',true,NaN]) {
  for(const i of [1,2,3]) {
    const args=['open',24,60,33]
    args[i]=invalid
    assert.throws(()=>compare(...args),RangeError)
  }
}
const run=(...args)=>spawnSync(process.execPath,[require.resolve('./queue-call'),...args],{encoding:'utf8'})
const output=run('--json')
assert.equal(output.status,0)
const cards=JSON.parse(output.stdout)
assert.deepEqual(cards[3],risky)
assert.deepEqual(cards.map(t=>[t.now.selected,t.answered.selected,t.silent.selected]),[
  ['C','B','C'],['C','C','C'],['C','B',null],['C',null,null],['C','A','A'],['C',null,null]
])
assert.match(run('--probe','offen','24','60').stdout,/0,724 s zu spät/)
for(const args of [['offen','2.1','0'],['offen','24',''],['open','0','0']]) {
  const bad=run('--probe',...args)
  assert.equal(bad.status,2)
  assert.equal(bad.stdout,'')
}
console.log('Queue inquiry: 363 starts, 121 queue bounds, '+replays+' independent path comparisons, '+bounds+' full queue sweeps and CLI controls passed')
