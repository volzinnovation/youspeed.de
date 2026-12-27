'use strict'
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const fixture = require('./fork-dock.json')
const decide = require('./fork-release.js').createReleaseReview()
const [a,b,c]=fixture.histories
const sample={dock:{...fixture,histories:[a,c]},stepUs:60,firstUs:0,lastUs:59,
  errorUs:10,delayUs:20,readUs:100}
const expected=decide(sample)
assert.equal(expected.decision,'read')
assert.equal(expected.command,null)
assert.equal(expected.maxReadUs,100)
assert.deepEqual(expected.afterRead,[
  {firstUs:0,lastUs:49,tick:2,spareUs:0,holdRangeUs:[120,169]},
  {firstUs:50,lastUs:59,tick:1,spareUs:0,holdRangeUs:[110,119]}
])
assert.deepEqual(decide({...sample,readUs:101}),{...expected,afterRead:[],missingUs:50,
  decision:'withhold',reason:'answer-too-late'})
assert.equal(decide({...sample,lastUs:49,readUs:60e6}).command.tick,2)
assert.equal(decide({...sample,firstUs:50}).command.tick,1)
assert.equal(decide({...sample,firstUs:49,lastUs:50}).decision,'read')
assert.equal(decide({...sample,dock:fixture}).reason,'impossible-phase')

// Independent oracle. Walk the original bypass ticks and delays, then use
// dynamic programming on the previous tick number to count command runs.
const start=898346400+(603419700-601766400)
const gap=(lo,hi=null)=>({lostUs:start+lo,restoredUs:hi===null?null:start+hi})
const thirds=[gap(20,80),gap(100,160),gap(180)]
const three=decide({...sample,dock:{...fixture,histories:thirds},errorUs:0,delayUs:0,readUs:0})
assert.deepEqual(three.afterRead.map(row=>row.tick),[0,1,2])
assert.equal(three.maxReadUs,0)

// The saved table expires even though a fresh decision is still possible.
const later={...sample,dock:{...fixture,histories:[gap(30,90),gap(150)]},errorUs:0,delayUs:0}
const saved=decide({...later,readUs:0})
assert.equal(saved.maxReadUs,90)
assert.deepEqual(saved.afterRead.map(row=>row.tick),[0,1])
for (const readUs of [1,90])
  assert.deepEqual(decide({...later,readUs}).afterRead.map(row=>row.tick),[2,1])
assert.equal(decide({...later,readUs:91}).missingUs,30)

function room(histories,delay) {
  const valid=Array.from({length:301},(_,i)=>{
    for (let d=0;d<=delay;d++) {
      const t=start+i+d
      if (t>900000000 || histories.some(h=>h && t>=h.lostUs && (h.restoredUs===null || t<h.restoredUs)))
        return false
    }
    return true
  })
  return valid.map((_,i)=>{
    let radius=0
    while (valid[i-radius] && valid[i+radius]) radius++
    return radius-1
  })
}

function oracle(input,capacity) {
  const {stepUs,firstUs,lastUs,errorUs,readUs}=input
  const options=[]
  let deadline=Infinity
  for (let phase=firstUs;phase<=lastUs;phase++) {
    const ticks=[]
    for (let h=phase;h<=300;h+=stepUs) {
      if (capacity[h]>=errorUs) ticks.push((h-phase)/stepUs)
    }
    if (!ticks.length) return {missingUs:phase,reason:'impossible-phase',maxReadUs:null}
    deadline=Math.min(deadline,phase+ticks.at(-1)*stepUs-errorUs)
    options.push(ticks)
  }
  const blind=options[0].some(k=>options.every(row=>row.includes(k)))
  const ready=blind?0:readUs
  let previous=new Map(), minimum=0
  for (const [i,ticks] of options.entries()) {
    const next=new Map()
    for (const k of ticks) if (firstUs+i+k*stepUs-errorUs>=ready)
      next.set(k,Math.min(previous.get(k)??Infinity,minimum+1))
    if (!next.size) return {missingUs:firstUs+i,reason:'answer-too-late',maxReadUs:deadline}
    previous=next
    minimum=Math.min(...next.values())
  }
  return {minimum,ready,maxReadUs:blind?null:deadline}
}

function verify(input,capacity) {
  const out=decide(input)
  const ref=oracle(input,capacity)
  assert.equal(out.maxReadUs,ref.maxReadUs)
  if (ref.reason) {
    assert.equal(out.decision,'withhold')
    assert.equal(out.command,null)
    assert.deepEqual(out.afterRead,[])
    assert.equal(out.missingUs,ref.missingUs)
    assert.equal(out.reason,ref.reason)
    return
  }
  assert.equal(out.decision,ref.minimum===1?'issue':'read')
  assert.equal(out.missingUs,null)
  assert.equal(out.command===null,ref.minimum!==1)
  if (out.command) assert.deepEqual(out.afterRead,[])
  const bands=out.command?[out.command]:out.afterRead
  assert.equal(bands.length,ref.minimum)
  let left=input.firstUs
  for (const row of bands) {
    assert.equal(row.firstUs,left)
    assert.ok(left<=row.lastUs)
    let spare=-1, tick=null
    for (let k=0;left+k*input.stepUs<=300;k++) {
      let margin=Infinity
      for (let p=left;p<=row.lastUs;p++) {
        const h=p+k*input.stepUs
        margin=Math.min(margin,capacity[h]??-1,h-ref.ready)
      }
      margin-=input.errorUs
      if (margin>spare) { spare=margin; tick=k }
    }
    assert.ok(spare>=0)
    assert.equal(row.spareUs,spare)
    assert.equal(row.tick,tick)
    assert.deepEqual(row.holdRangeUs,[left,row.lastUs].map(p=>p+tick*input.stepUs))
    left=row.lastUs+1
  }
  assert.equal(left,input.lastUs+1)
}

let checks=0
for (const histories of [[null],[a,b,c],[a,c],[b],thirds,[gap(125,126),gap(200,201)],
  [gap(50,250),gap(300)],[gap(61,74),gap(118,166),gap(246)]]) {
  for (const delayUs of [0,20]) {
    const capacity=room(histories,delayUs)
    for (const stepUs of [7,17,30,60,99,100,150,301]) {
      const p=Math.floor(stepUs/3)
      for (const [firstUs,lastUs] of [[0,stepUs-1],[p,p],[p,2*p]]) {
        for (const errorUs of [0,10]) for (const readUs of [0,1,100,101,300]) {
          verify({dock:{...fixture,histories},stepUs,firstUs,lastUs,errorUs,delayUs,readUs},capacity)
          checks++
        }
      }
    }
  }
}

const large=decide({...sample,dock:{...fixture,branch:'bridge',histories:[null]},
  firstUs:0,lastUs:999999,stepUs:1000000,errorUs:1000000,delayUs:10000000})
assert.equal(large.command.tick,6)
assert.equal(large.command.spareUs,4346701)
for (const patch of [{firstUs:4,lastUs:2},{lastUs:60},{firstUs:0.1},{lastUs:true},{readUs:-1},
  {readUs:60000001},{readUs:NaN},{stepUs:0},{dock:{...fixture,synthetic:false}},{phaseUs:5}])
  assert.throws(()=>decide({...sample,...patch}),RangeError)
const run=(arg,input=sample)=>spawnSync(process.execPath,[require.resolve('./fork-release.js'),arg],
  {input:JSON.stringify(input),encoding:'utf8',timeout:20000})
assert.deepEqual(JSON.parse(run('--stdin').stdout),expected)
assert.match(run('--bericht').stdout,/Keine Fahranweisung[\s\S]*100 µs[\s\S]*Impuls 2[\s\S]*Impuls 1/)
assert.equal(run('--stdin',{...sample,lastUs:60}).status,2)
assert.match(run('--karte').stdout,/Erst nachmessen[\s\S]*0–49 µs → Impuls 2[\s\S]*50–59 µs → Impuls 1/)
assert.match(run('--karte',{...sample,lastUs:49}).stdout,/Ein gemeinsamer Impuls genügt/)
for (const patch of [{readUs:101},{dock:fixture}]) {
  const receipt=run('--karte',{...sample,...patch})
  assert.equal(receipt.status,0)
  assert.match(receipt.stdout,/Keine Zusage/)
  assert.doesNotMatch(receipt.stdout,/Impuls/)
}
assert.equal(run('--unknown').status,2)
console.log({checks,maxReadUs:expected.maxReadUs,bridgeSpareUs:large.command.spareUs})
