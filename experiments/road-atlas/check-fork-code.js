'use strict'
const assert=require('node:assert/strict')
const {spawnSync}=require('node:child_process')
const {encode,decode}=require('./fork-code')
const [early,,late]=require('./fork-dock.json').histories

// Independent clock replay. Even the smallest index 4 can miss the
// second loss, and every later index then misses with the same offsets.
assert.ok(early.lostUs+51+4*31+10+20>=late.lostUs)
const deadlines=Array.from({length:232},(_,nominal)=>{
  let latest=Infinity
  for (const start of [49,50,51]) for (let jitter=-10;jitter<=10;jitter++) {
    const fired=nominal+jitter
    for (let travel=0;travel<=20;travel++) {
      const arrival=early.lostUs+start+fired+travel
      if (arrival<early.restoredUs || arrival>=late.lostUs) return -1
    }
    latest=Math.min(latest,fired)
  }
  return latest
})
const states=[]
for (let p=31;p<=58;p++) for (let f=0;f<p;f++) {
  const choices=[51,52].map(r=>{
    const ticks=[0,1,2,3].filter(k=>deadlines[f+k*p]>=r)
    return ticks.length ? ticks : [null]
  })
  states.push({p,f,choices})
}
assert.equal(states.length,1246)

// If the reader knew the arrival time, one letter per distinct earliest
// outcome would suffice. Each outcome is mandatory on at least one input.
for (const [i,n] of [2,3].entries()) {
  const all=states.map(row=>row.choices[i])
  const forced=new Set(all.filter(xs=>xs.length===1).map(([v])=>v))
  assert.equal(forced.size,n)
  assert.ok(all.every(([v])=>forced.has(v)))
}

function incompatiblePairs(values,test) {
  for (const [i,a] of values.entries()) for (const b of values.slice(i+1))
    assert.ok(test(a,b),'No separating observation for '+a+' and '+b)
}

function verify(row,top,goal,letters,nPeriods,nPhases,waits) {
  const split=row.separate
  assert.deepEqual([row.maxPeriodUs,row.goal,row.letters],[top,goal,letters.split('')])
  const inputs=states.filter(({p})=>p<=top).map(({p,f,choices})=>({
    p,f,options:goal==='earliest' ? choices.map(([k])=>[k]) : choices
  }))
  const at=([p,f])=>inputs.find(s=>s.p===p && s.f===f).options
  const conflict=(a,b)=>a.some((ks,i)=>ks.every(k=>!b[i].includes(k)))
  const anchors=row.incompatiblePairsUs.map(at)
  assert.equal(anchors.length,letters.length)
  incompatiblePairs(anchors,conflict)

  // Each anchor fixes its entire two-time response. At minimum alphabet
  // size there is no spare letter, even for an arbitrary encoder.
  assert.ok(anchors.every(a=>a.every(xs=>xs.length===1)))
  const forced=anchors.map(a=>a.map(([k])=>k))
  let unavoidable=0, delayed=0, extra=0, missed=0, served=0
  const used=new Set(), cells=new Map(), refusals=[]
  for (const {p,f,options} of inputs) {
    const code=encode(p,f,goal)
    used.add(code)
    const possible=forced.filter(pair=>pair.every((k,i)=>options[i].includes(k)))
    assert.ok(possible.length)
    unavoidable+=Math.min(...possible.map(pair=>pair.filter((k,i)=>k!==options[i][0]).length))
    const pi=split.periodStartsUs.filter(x=>x<=p).length-1
    const fi=split.phaseStartsUs.filter(x=>x<=f).length-1
    const letter=split.codeByBand[pi][fi]
    for (const [i,ks] of options.entries()) {
      const r=51+i, k=decode(code,r)
      assert.ok(ks.includes(k))
      if (k===null) refusals.push({periodUs:p,phaseUs:f,readyUs:r})
      else {
        served++
        if (!ks.includes(options[0][0])) missed++
        if (k!==ks[0]) delayed++
        extra=Math.max(extra,(k-ks[0])*p)
      }
      const key=[pi,fi,r].join('/')
      if (!cells.has(key)) cells.set(key,{tick:decode(letter,r),all:[]})
      cells.get(key).all.push(ks)
    }
  }
  assert.equal([...used].sort().join(''),letters)
  assert.equal(delayed,unavoidable)
  assert.deepEqual([row.served,row.delayed,row.maxExtraUs,row.refused,row.missedByEarlyRule],
    [served,delayed,extra,refusals,missed])
  assert.deepEqual([served,delayed,extra,missed],[top===57?2376:2491,goal==='stop'?27:0,goal==='stop'?57:0,27])
  assert.deepEqual(refusals,top===57?[]:[{periodUs:58,phaseUs:3,readyUs:52}])

  // For the advertised separate partitions, each cell must pick the
  // earliest common answer. A different partition might reduce the delay.
  let splitWaits=0
  assert.equal(cells.size,nPeriods*nPhases*2)
  for (const {tick,all} of cells.values()) {
    assert.equal(tick,all[0].find(k=>all.every(xs=>xs.includes(k))))
    splitWaits+=all.filter(xs=>xs[0]!==tick).length
  }
  assert.equal(splitWaits,waits)
  assert.equal(split.delayed,waits)
  assert.deepEqual([split.periodStartsUs.length,split.incompatiblePeriodsUs.length,
    split.phaseStartsUs.length,split.incompatiblePhasesUs.length],[nPeriods,nPeriods,nPhases,nPhases])
  // Holding one coordinate fixed prevents the other sender from helping.
  incompatiblePairs(split.incompatiblePeriodsUs,(p,q)=>
    inputs.some(s=>s.p===p && s.f<q && conflict(s.options,at([q,s.f]))))
  incompatiblePairs(split.incompatiblePhasesUs,(f,g)=>
    inputs.some(s=>s.f===f && g<s.p && conflict(s.options,at([s.p,g]))))
}

function cli(status,...args) {
  const res=spawnSync(process.execPath,[require.resolve('./fork-code'),...args],{encoding:'utf8'})
  assert.equal(res.status,status,res.stderr)
  if (status) {
    assert.equal(res.stdout,'')
    assert.match(res.stderr,/Keine Zusage/)
  }
  return res.stdout
}
const study=JSON.parse(cli(0,'--json'))
assert.deepEqual([study.synthetic,study.readyUs,study.cases.length],[true,[51,52],3])
verify(study.cases[0],57,'stop','AB',5,6,259)
verify(study.cases[1],58,'stop','ABC',6,8,258)
verify(study.cases[2],58,'earliest','ABCD',28,29,0)
const card=cli(0,'--bericht')
assert.match(card,/C · Impuls 1 · keine Zusage/)
assert.match(card,/D · Impuls 1 · Impuls 2/)
assert.match(cli(0,'--lesen','57','4'),/→ B/)
assert.match(cli(0,'--frueh','57','4'),/→ D/)
assert.match(cli(0,'--antwort','D','51'),/Impuls 1/)
assert.match(cli(0,'--antwort','D','52'),/Impuls 2/)
assert.match(cli(0,'--antwort','C','52'),/Keine Zusage/)
cli(2,'--lesen','57','4','51')
cli(2,'--antwort','B','53')
for (const args of [[30,0],[59,0],[57,-1],[57,57],[56,0.5],['57',0],[57,0,51]])
  assert.throws(()=>encode(...args),RangeError)
for (const args of [['B','52'],['C',50],['D',51.5],['a',51],[null,52]])
  assert.throws(()=>decode(...args),RangeError)
console.log('Ost: 2,492 timed cases, one refusal. Minimal alphabets and 27 forced waits verified.')
