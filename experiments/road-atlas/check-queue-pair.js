'use strict'
const assert=require('node:assert/strict')
const {spawnSync}=require('node:child_process')
const {createPair,windows}=require('./queue-pair')
const pair=createPair()
const near=(x,y)=>assert.ok(Math.abs(x-y)<1e-7,x+' vs '+y)
const data=JSON.parse(require('node:fs').readFileSync(require.resolve('./karlsruhe.js'),'utf8')
  .trim().replace(/^const region = /,'').replace(/;$/,''))
const {simulate}=require('./departures').experiment(data)
const {base,alternatives}=require('./failures').failureStudy(data)

// Bypass the old and new desk rankings. Replay the two queue endpoints
// directly. For each caller pick a stop before joining the two worlds.
function reference(t,elapsed,report) {
  const reachable=[]
  for(const [i,{id,stop}] of alternatives.entries()) {
    if(id==='B'&&!report) continue
    const ends=[0,[t.aLimit,t.bLimit,0][i]].map(queueSeconds=>{
      const trip=simulate({...base,stop,queueSeconds,start:78480+elapsed,
        closures:t.road==='open'?[]:[4818690]})
      assert.equal(trip.status,'modeled')
      return trip.arrival
    })
    reachable.push({id,ends,elapsed})
  }
  return reachable.sort((a,b)=>a.ends[1]-b.ends[1])[0]
}

// Enumerate joint assignments AND simultaneous queue endpoints for the
// two immediate and two actual trips. Reuse an unchanged trip exactly.
let worlds=0
function audit(t) {
  const now=reference(t,0,false)
  const wait=[reference(t,t.delay,false),reference(t,t.delay,true)]
  for(const [name,recipients] of Object.entries({uncertain:[0,1,2,3],one:[1,2],first:[1],second:[2],both:[3]})) {
    const scenario=t.scenarios[name]
    const scores=[]
    for(const action of ['SS','SW','WS','WW']) {
      const trials=[]
      for(const mask of recipients) {
        const trips=[...action].map((c,i)=>c==='S'?now:wait[mask>>i&1])
        for(let v=0;v<16;v++) {
          const gains=[],margins=[]
          for(const [i,trip] of trips.entries()) {
            const baseEnd=v>>i&1
            const end=trip.id===now.id&&!trip.elapsed?baseEnd:v>>(i+2)&1
            gains.push(now.ends[baseEnd]-trip.ends[end])
            margins.push(t.callers[i].deadline-trip.ends[end])
          }
          trials.push({gains,margins})
          worlds++
        }
      }
      const opt=scenario.options.find(o=>o.action===action)
      const score=Math.min(...trials.map(({gains:[x,y]})=>x+y))
      near(opt.minTotalGain,score)
      const fits=trials.every(p=>Math.min(...p.margins)>=0)
      const noLoss=trials.every(p=>Math.min(...p.gains)>=0)
      assert.equal(opt.covered,fits)
      assert.equal(opt.noLater,noLoss)
      for(const i of [0,1]) {
        near(opt.minMargin[i],Math.min(...trials.map(p=>p.margins[i])))
        near(opt.minGain[i],Math.min(...trials.map(p=>p.gains[i])))
      }
      if(fits) scores.push({action,score,noLoss})
    }
    function best(choices) {
      return choices.find(c=>choices.every(v=>c.score>=v.score))?.action??null
    }
    assert.equal(scenario.bestTotal,best(scores))
    assert.equal(scenario.bestNoLater,best(scores.filter(c=>c.noLoss)))
  }
}

const risky=pair('open',23,6,59,60)
near(risky.outcomes.WW.first.totalGain,0.1407466667)
near(risky.outcomes.WW.second.totalGain,0.1407466667)
near(risky.callers[0].silent.margin,-0.0573333333)
near(risky.callers[1].silent.margin,0.9426666667)
assert.equal(risky.callers[0].silent.selected,null)
assert.equal(risky.callers[1].silent.selected,'C')
assert.equal(risky.scenarios.one.bestTotal,'SS')
assert.equal(risky.scenarios.first.bestTotal,'WS')
assert.equal(risky.scenarios.second.bestTotal,'SW')
assert.deepEqual(risky.outcomes.SW.first.phases,['now','silent'])
assert.deepEqual(risky.outcomes.WS.second.phases,['silent','now'])
assert.deepEqual(pair('open',23,6,60,59).callers,[...risky.callers].reverse())

const saved=pair('open',23,6,59,60,33)
assert.equal(saved.scenarios.one.bestTotal,'WW')
assert.equal(saved.scenarios.one.bestNoLater,'SS')
assert.equal(saved.scenarios.uncertain.bestTotal,'SS')
assert.equal(pair('open',23,6,59,60,34).scenarios.one.bestTotal,'SS')
assert.equal(pair('open',23,7,59,60,33).scenarios.one.bestTotal,'SS')
const drift=pair('open',23,6,59,60,29)
near(drift.outcomes.WW.first.totalBoundGain,2.7193942857)
near(drift.outcomes.WW.first.totalGain,-55.2806057143)
assert.equal(drift.scenarios.one.bestTotal,'SS')
const later=pair('open',24,0,61,62)
assert.equal(later.callers[0].silent.selected,'C') // missed the old 22:01 cutoff
assert.equal(later.callers[0].now.rows[1].reason,'expired')
const early=pair('open',23,0,0,60)
assert.equal(early.scenarios.one.bestTotal,null)
assert.equal(early.scenarios.first.bestNoLater,'WS')
assert.equal(early.scenarios.second.bestTotal,null)

const run=(...args)=>spawnSync(process.execPath,[require.resolve('./queue-pair'),...args],{encoding:'utf8'})
const examples=JSON.parse(run('--json').stdout)
assert.deepEqual(examples[1],risky)
assert.deepEqual(examples[4],drift)
assert.match(run('--probe','offen','23','6','59','60').stdout,/-0,057 s/)
for(const example of examples) audit(example)
for(const road of ['open','closed','unknown']) {
  for(const [delay,q,d1,d2,a] of [[0,0,60,60,0],[0,120,59,60,29],[120,120,120,120,120],
    [1,6,58,59,120],[23,0,0,60,120],[25,32,63,59,33],[60,59,0,120,29]]) {
    audit(pair(road,delay,q,d1,d2,a))
  }
}
assert.deepEqual(windows('open',6,59,60).oneFreshBothWait,{
  firstOnTime:[[0,22]],secondOnTime:[[0,23]],sumEarlier:[[0,23]],
  bothOnTimeAndSumEarlier:[[0,22]],bothOnTimeAndNeitherLater:[[0,0]]})
const sweep=JSON.parse(run('--fenster','offen','6','59','60','33').stdout).oneFreshBothWait
assert.deepEqual(sweep.bothOnTimeAndSumEarlier,[[0,23]])
for(const v of [-1,121,1.2,'59',NaN,null,true]) {
  assert.throws(()=>pair('open',23,6,v,60),RangeError)
  assert.throws(()=>pair('open',23,6,59,v),RangeError)
}
for(const args of [['--probe','offen','23','6','59'],['--probe','offen','23','6','59',''],
  ['--fenster','gesperrt','6','59','121'],['--fenster','open','6','59','60']]) {
  const bad=run(...args)
  assert.equal(bad.status,2)
  assert.equal(bad.stdout,'')
}
console.log('PASS: '+worlds+' joint endpoint checks, unequal deadlines, two delay sweeps and CLI controls')
