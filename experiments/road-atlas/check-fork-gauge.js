'use strict'
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const { sheet } = require('./fork-inspect.js')
const { createGauge } = require('./fork-gauge.js')
const gauge = createGauge()
const report = gauge.report()

// Forward simulation using only the two printed lines and the handout's
// deadlines. Either timely bulletin permits the other branch as fallback.
// Both checkpoint permissions must still arrive before their deadlines.
const [first,second] = sheet().split('\n').filter(line=>/^ +\d+ +\d+,/.test(line))
  .map(line=>line.trim().split(/\s+/).slice(1,4))
assert.deepEqual(first.slice(0,2),second.slice(0,2))
assert.deepEqual([+first[2],+second[2]],[501,502])
function raw(label) {
  const ms = Number(label.replace(',',''))
  const stamps = []
  for (let t=1000*(ms-1);t<1000*(ms+1);t++)
    if (Math.round(t/1000)===ms) stamps.push(t)
  assert.equal(stamps.length,1000)
  return stamps
}
const bridge=raw(second[0]), bypass=raw(second[1])
const mask = (b,u,d)=>b+d<=657640800 && u+d<=605796000 &&
  (b+d<=603420000 || u+d<=603420000)?1:2
const bits = new Map()
for (const b of bridge) {
  // Extremes of the independent U range give the same answer for each B.
  assert.equal(mask(b,bypass.at(-1),501),1)
  assert.equal(mask(b,bypass[0],502),mask(b,bypass.at(-1),502))
  bits.set(b,mask(b,bypass[0],502))
}
assert.deepEqual(bridge.filter(t=>bits.get(t)===2),[603419499])
assert.equal(report.firstLateUs,603419499)
for (const u of bypass) {
  assert.equal(mask(bridge[0],u,502)|mask(bridge.at(-1),u,502),3)
  assert.equal(gauge.inspect('U','vor',1,0,0,u).decision,'?')
}
assert.deepEqual(report.bypass,{G:0,N:0,'?':1000})

// Find all working unshifted steps and all working millisecond phases
// independently by grouping displayed labels for every true stamp.
const round=(t,q,p)=>p+q*Math.round((t-p)/q)
for (const shift of [0,502]) {
  const steps=[], phases=[]
  function works(q,p) {
    const results = new Map()
    for (const t of bridge) {
      const reading=round(t+shift,q,p)
      results.set(reading,(results.get(reading)||0)|bits.get(t))
    }
    return !Array.from(results.values()).includes(3)
  }
  for (let q=1;q<=1000;q++) if (works(q,0)) steps.push(q)
  for (let p=0;p<1000;p++) if (works(1000,p)) phases.push(p)
  assert.deepEqual(steps,shift?report.alignedAfter:report.alignedBefore)
  assert.deepEqual(steps,shift?[1,2,82,193]:[1,2,6,7,13,18,38,79,91,114,342,553])
  assert.deepEqual(phases,[shift?501:999])
}

// Enumerate every admissible measurement error. Keep a bit for each
// possible verdict in each reading. Then count true stamps for which
// every permitted display settles the question, even the worst one.
let projections=0
function forward(q,p,j,shift=0) {
  const stage=shift?'nach':'vor'
  const groups = new Map()
  for (const t of bridge) for (let e=-j;e<=j;e++) {
    const label=round(t+shift+e,q,p)
    const group=groups.get(label) || {first:t,bits:0}
    group.last=t
    group.bits|=bits.get(t)
    groups.set(label,group)
    projections++
  }
  const key=['','G','N','?']
  for (const [label,{first,last,bits}] of groups) {
    const evidence=gauge.inspect('B',stage,q,p,j,label)
    assert.deepEqual(evidence.windows,[{stage,first,last,decision:key[bits]}])
    assert.equal(evidence.decision,key[bits])
  }
  const counts={G:0,N:0,'?':0}
  for (const t of bridge) {
    let seen=0
    for (let e=-j;e<=j;e++) seen|=groups.get(round(t+shift+e,q,p)).bits
    counts[key[seen]]++
  }
  assert.deepEqual(gauge.instrument('B',stage,q,p,j).counts(),counts)
  return counts
}

for (const {jitter:j,phase,exact,fixed,tuned} of report.trials) {
  assert.deepEqual(forward(1,0,j),exact)
  assert.deepEqual(forward(1000,999,j),fixed)
  assert.deepEqual(forward(1000,phase,j),tuned)
  assert.deepEqual(exact,tuned)
}
assert.deepEqual(forward(1000,998,1),{G:997,N:0,'?':3})
assert.deepEqual(forward(1000,999,1),{G:0,N:0,'?':1000})
assert.deepEqual(forward(10,0,0),{G:995,N:0,'?':5})
forward(553,0,3)
forward(193,0,7,502)
forward(1000,501,0,502)

// A collision even before rounding proves impossibility on any grid.
// Count unavoidable abstentions for every supported error radius.
const negative = bridge.find(t=>bits.get(t)===2)
for (let j=0;j<=1000;j++) {
  let overlap=0
  for (const t of bridge) if (bits.get(t)===1 && t+j>=negative-j) overlap++
  const unavoidable=overlap===0?0:overlap+1
  const trial=gauge.trial(j)
  assert.equal(trial.tuned['?'],unavoidable)
  assert.deepEqual(trial.exact,trial.tuned)
}

// Knowing an observed reading and promising a decision before seeing
// any reading lead to different tolerances for the same nominal value.
const {stampUs:t,maxErrorGivenLabelUs:j1,maxErrorForEveryLabelUs:j2}=report.centre
assert.deepEqual([t,j1,j2],[603419000,498,249])
const decide=(j,label)=>gauge.inspect('B','vor',1,0,j,label).decision
assert.equal(decide(j1,t),'G')
assert.equal(decide(j1+1,t),'?')
for (let e=-j2;e<=j2;e++) assert.equal(decide(j2,t+e),'G')
assert.equal(decide(j2+1,t+j2+1),'?')

const lost = report.missingTag
assert.equal(lost.decision,'?')
assert.deepEqual(lost.windows.map(w=>[w.stage,w.first,w.last,w.decision]),
  [['vor',603419499,603419499,'N'],['nach',603418997,603418997,'G']])
assert.equal(gauge.inspect('B','offen',1,0,0,603418500).decision,'G')
assert.equal(gauge.inspect('B','offen',1,0,0,603420001).decision,'N')
for (const args of [['B','vor',1,0,0,603419500],['B','offen',1,0,0,603420002],
  ['B','vor',1000,999,1,603419000],['B','vor',1001,0,0],['B','vor',2,2,0],
  ['X','vor',1,0,0],['B','',1,0,0],['B','vor',1,0,-1],['B','vor',1,0,1.5]])
  assert.throws(()=>gauge.inspect(...args),RangeError)

function run(...args) {
  return spawnSync(process.execPath,[require.resolve('./fork-gauge.js'),...args],{encoding:'utf8',timeout:15000})
}
assert.deepEqual(JSON.parse(run('--json').stdout),report)
assert.match(run().stdout,/997 Stempel/)
assert.match(run('--pruefen','B','offen','1','0','0','603419499').stdout,/Offen\./)
const wrong=run('--pruefen','B','vor','1','0','0','603419500')
assert.equal(wrong.status,2)
assert.equal(wrong.stdout,'')
console.log({grids:4000,projections,errorRadii:1001,coarsestBefore:report.alignedBefore.at(-1),
  coarsestAfter:report.alignedAfter.at(-1),oneMicrosecond:report.trials[1]})
