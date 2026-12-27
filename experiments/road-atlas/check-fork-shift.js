'use strict'
const assert = require('node:assert/strict')
const { createHash } = require('node:crypto')
const { readFileSync } = require('node:fs')
const { spawnSync } = require('node:child_process')
const { createShift, answer, card } = require('./fork-shift')
for (const [file,hash] of [
  ['fork-provider.json','bf6bf9fc1aa801cc9447fff266cd959b2cdcd45fb07469b3e402153433a68943'],
  ['fork-dock.json','c9a23fb402469c5fe8c19440d1e099c5f5e8836fb7d47023a5a7de3b09f7fce7']
]) assert.equal(createHash('sha256').update(readFileSync(require.resolve('./'+file))).digest('hex'),hash)
const inspect=createShift()
const sample=(lowUs,highUs,widthUs,readyUs)=>({synthetic:true,lowUs,highUs,widthUs,readyUs})

// Independent replay of physical time in the fixture. The elapsed time
// before the earliest pulse is the last possible answer for that pulse.
const deadline=Array.from({length:301},(_,h)=>{
  let last=Infinity
  for (const shift of [49,50,51]) for (let e=-10;e<=10;e++) for (let extra=0;extra<=20;extra++) {
    const dock=899999700+shift+h+e+extra
    if (dock<899999800 || dock>=899999900) return -1
    last=Math.min(last,h+e)
  }
  return last
})
assert.equal(deadline.findIndex(t=>t>=0),61)
assert.equal(deadline.findLastIndex(t=>t>=0),118)

// Enumerate all candidate indices. Even the earliest index 4 is after
// the last usable nominal time. Bit k denotes index k.
const ticks=[0,1,2,3]
function choices(low,high) {
  const states=[]
  for (let p=low;p<=high;p++) for (let f=0;f<p;f++) {
    const byTick=ticks.map(k=>deadline[f+k*p])
    states.push({p,f,byTick,last:Math.max(...byTick)})
  }
  return states
}
function groups(states,width) {
  const masks=[]
  for (const s of states) {
    const i=width?Math.floor(s.f/width):0
    masks[i]=(masks[i]??15)&s.mask
  }
  return masks
}
function validTable(plan,masks) {
  let index=0
  for (const row of plan) {
    assert.equal(row.firstAnswer,index)
    assert.ok(index<=row.lastAnswer && ticks.includes(row.tick))
    while (index<=row.lastAnswer) assert.ok(masks[index++]&(1<<row.tick))
  }
  assert.equal(index,masks.length)
}
function witness(c,width,low,high,ready) {
  const {needs:a,allows:b}=c
  for (const w of [a,b]) {
    assert.ok(w.periodUs>=low && w.periodUs<=high && w.phaseUs>=0 && w.phaseUs<w.periodUs)
    assert.equal(width?Math.floor(w.phaseUs/width):0,c.answer)
  }
  assert.ok(a.minTick>b.maxTick)
  assert.ok(a.phaseUs+(a.minTick-1)*a.periodUs<Math.max(61,ready+10))
  assert.ok(b.phaseUs+(b.maxTick+1)*b.periodUs>118)
}
const subsets=Array.from({length:16},(_,mask)=>({mask,n:ticks.filter(k=>mask&(1<<k)).length}))
const counts={immediate:0,read:0,phase:0,calibrated:0,none:0}
for (let l=31;l<=58;l++) for (let u=l;u<=58;u++) {
  const states=choices(l,u)
  const fixed=ticks.filter(k=>states.every(s=>s.byTick[k]>=0))
  const latest=Math.min(...states.map(s=>s.last))
  for (const time of [0,51,52,53,60,69,70,78,79,300]) {
    for (const s of states) s.mask=ticks.reduce((m,k)=>s.byTick[k]>=time?m|(1<<k):m,0)
    const exact=groups(states,1)
    const distinct=[...new Set(states.map(s=>s.mask))]
    const minCount=Math.min(...subsets.filter(x=>distinct.every(m=>m&x.mask)).map(x=>x.n))
    for (const width of [0,1,2,3,4,5,6,7,8,58]) {
      const row=inspect(sample(l,u,width,time))
      const expected=groups(states,width)
      assert.equal(row.supported,expected.every(Boolean))
      if (row.supported) validTable(row.plan,expected)
      else witness(row.conflict,width,l,u,time)
      if (fixed.length) {
        assert.equal(row.decision,'immediate')
        assert.ok(fixed.includes(row.tick))
        counts.immediate++
      } else if (row.supported) {
        assert.equal(row.decision,'read')
        counts.read++
      } else {
        assert.equal(row.decision,'withhold')
        assert.equal(row.plan,undefined)
        const alt=row.alternative
        if (time>latest) {
          assert.equal(alt.kind,'none')
          assert.equal(alt.latestCalibratedUs,latest)
          const witness=states.find(s=>s.p===alt.periodUs && s.f===alt.phaseUs)
          assert.equal(witness.last,latest)
          assert.equal(witness.mask,0)
          assert.equal(alt.nextNominalUs,latest+10+witness.p)
          assert.ok(alt.nextNominalUs>118)
        } else if (exact.every(Boolean)) {
          assert.equal(alt.kind,'phase')
          validTable(alt.bands,exact)
        } else {
          assert.equal(alt.kind,'calibrated')
          witness(alt.phaseConflict,1,l,u,time)
          assert.equal(alt.ticks.length,minCount)
          for (const s of states) {
            const selected=alt.ticks.find(k=>s.f+k*s.p>=alt.thresholdUs)
            assert.ok(s.byTick[selected]>=time)
          }
        }
        counts[alt.kind]++
      }
    }
  }
}

const primary=sample(56,57,5,51)
const ok=inspect(primary)
assert.equal(answer(ok,0,51),2)
assert.equal(answer(ok,1,51),1)
assert.equal(answer(ok,11,0),1)
assert.equal(answer(ok,0,51,1),null)
assert.equal(answer(ok,1,51,11),1)
assert.equal(answer(ok,2,51,1),null)
assert.equal(answer(ok,1,51,12),null)
assert.equal(answer(structuredClone(ok),1,51),null)
assert.throws(()=>{ok.plan[0].tick=1},TypeError)
assert.throws(()=>card(structuredClone(ok)),/original rehearsal/)
// Compare each reported arrival range with every hidden state, including
// a late phase that excludes one of the proposed periods.
let ranges=0
for (const row of [ok,inspect(sample(31,40,1,51)),inspect(sample(57,58,1,51))]) {
  const cases=choices(row.lowUs,row.highUs)
  for (let a=0;a<=Math.floor((row.highUs-1)/row.widthUs);a++) for (let end=a;end*row.widthUs<row.highUs;end++) {
    const tick=answer(row,a,51,end)
    if (tick===null) continue
    const holds=cases.filter(x=>a<=Math.floor(x.f/row.widthUs) && Math.floor(x.f/row.widthUs)<=end)
      .map(x=>x.f+tick*x.p)
    const expected='bei +'+(Math.min(...holds)+49-10)+' bis +'+(Math.max(...holds)+51+10+20)+' µs'
    assert.ok(card(row,[a,51,end]).includes(expected))
    ranges++
  }
}
for (const pair of [[0,52],[0,-1],[-1,51],[12,51],[true,1],[0.5,50]]) {
  assert.equal(answer(ok,...pair),null)
  assert.doesNotMatch(card(ok,pair),/passt Impuls|→/)
}
const immediate=inspect(sample(31,39,0,300))
assert.equal(immediate.supported,false)
assert.match(card(immediate),/Keine Messung nötig[^]*bei \+101 bis \+197 µs/)
const refused=inspect(sample(56,57,4,51))
assert.equal(answer(refused,1,51),null)
assert.equal(refused.alternative.kind,'phase')
assert.deepEqual(inspect(sample(57,58,1,51)).alternative.ticks,[1,2])
assert.throws(()=>{refused.alternative.bands[0].tick=1},TypeError)
assert.match(card(refused),/Liegt der Versatz unter 5 µs/)
assert.deepEqual(inspect(sample(31,40,1,69)).alternative.ticks,[1,2,3])
assert.equal(inspect(sample(31,40,1,70)).alternative.kind,'none')
for (const bad of [{lowUs:30},{lowUs:58},{highUs:59},{readyUs:301},{readyUs:0.1},
                   {synthetic:false},{widthUs:-1},{widthUs:true},{widthUs:59},{unknown:0}])
  assert.throws(()=>inspect({...primary,...bad}),RangeError)
const run=(args,input)=>spawnSync(process.execPath,['fork-shift.js',...args],{cwd:__dirname,encoding:'utf8',input})
const pair=[primary,{...primary,widthUs:4}]
assert.deepEqual(JSON.parse(run(['--stdin'],JSON.stringify(pair)).stdout),[ok,refused])
const bad=run(['--stdin'],JSON.stringify([primary,null]))
assert.equal(bad.status,2)
assert.equal(bad.stdout,'')
assert.match(run(['--karte','56','57','5','51','0','51']).stdout,/passt Impuls 2/)
assert.match(run(['--karte','56','57','5','51','0','52']).stdout,/Keine Zusage/)
assert.match(run(['--karte','56','57','5','51','0-1','51']).stdout,/Keine Zusage/)
assert.match(run(['--karte','56','57','5','51','1-2','51']).stdout,/bei \+100 bis \+152 µs/)
assert.match(run(['--bericht']).stdout,/Versatz 4 µs[^]*Takt 58[^]*Neu planen/)
console.log({checked:Object.values(counts).reduce((sum,n)=>sum+n,0),ranges,counts})
