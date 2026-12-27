'use strict'
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const { choices,inspect,explain,sheet } = require('./fork-inspect.js')
const run=(input,...args)=>spawnSync(process.execPath,[require.resolve('./fork-inspect'),...args],
  {input,encoding:'utf8',timeout:15000})
const handout=run('','--blatt')
assert.equal(handout.status,0)
assert.equal(handout.stdout,sheet()+'\n')
assert.doesNotMatch(handout.stdout,/Lösung|Geöffnet wurde|richtig ·|bleibt U|\x1b|https?:|\.js\b/)
for (const missing of [null,Array(6),['B'],['G','N','B','B','?U','?']])
  assert.throws(()=>inspect(missing),/Sechs/)
for (const ballot of ['', 'G B ?U', 'G B ? N U ?U','G B ?U N U ?B N','G U B B U X\nG B ?U N U ?B']) {
  const failed=run(ballot)
  assert.equal(failed.status,2)
  assert.equal(failed.stdout,handout.stdout+'\nSechs Kürzel mit Leerzeichen abgeben. Die Eingabetaste schließt die Wahl ab.\n')
  assert.doesNotMatch(failed.stderr,/Lösung|Geöffnet wurde/)
}

// Read the actual printed labels and round raw stamps forward.
// Search silent decisions at the fork or either receipt. No new
// observation occurs in between, and delay cannot improve arrival.
const fork=601766400
function possible(b,u) {
  for (const t of [fork,b,u]) {
    if (b>t && u>t) continue // whichever fallback is picked, the other loses
    const db=Math.min(t,b), du=Math.min(t,u)
    const dockB=876000000+db-fork+Math.max(0,b-db-31874400)
    const dockU=898346400+du-fork+Math.max(0,u-du-2376000)
    if (dockB<=900e6 && dockU<=900e6) return true
  }
  return false
}
function match(label) {
  const ms=Number(label.replace(',',''))
  const list=[]
  for (let t=1000*(ms-1);t<1000*(ms+1);t++)
    if (Math.round(t/1000)===ms) list.push(t)
  assert.equal(list.length,1000)
  return list
}
const rows=sheet().split('\n').filter(line=>/^[ ]+\d+ +\d+,/.test(line))
assert.equal(rows.length,6)
const votes='G B ?U N U ?B'
const result=inspect(choices(votes))
assert.deepEqual(result.map(r=>r.answer),['G','B','?','N','U','?'])
assert.ok(result.every(r=>r.correct))
assert.deepEqual(result[0].rule,{timer:603420000,fallback:'U'})
const trials=['B','U','?B','?U','G','N'].map(k=>inspect(Array(6).fill(k)))
let total=0
for (const [i,row] of rows.entries()) {
  const [,b,u,delay]=row.trim().split(/\s+/)
  const stamps=[match(b),match(u)], d=Number(delay)
  assert.deepEqual(result[i].earliest,stamps.map(axis=>axis[0]+d))
  assert.deepEqual(result[i].latest,stamps.map(axis=>axis.at(-1)+d))
  const masks=[new Uint8Array(1000),new Uint8Array(1000)]
  for (let x=0;x<1000;x++) for (let y=0;y<1000;y++) {
    const bit=possible(stamps[0][x]+d,stamps[1][y]+d)?1:2
    masks[0][x]|=bit
    masks[1][y]|=bit
    total++
  }
  const decision=mask=>['','G','N','?'][mask]
  const all=decision(masks[0].reduce((a,b)=>a|b,0))
  const unique=masks.findIndex(axis=>!axis.includes(3))
  assert.equal(result[i].answer,all==='?'?['B','U'][unique]??'?':all)
  for (const [j,mask] of masks.entries()) {
    const counts={G:0,N:0,'?':0}
    for (const bit of mask) counts[decision(bit)]++
    assert.deepEqual(result[i].counts[j],counts)
  }
  for (const trial of trials) {
    const {vote,correct,reading}=trial[i]
    assert.equal(correct,result[i].answer===vote[0])
    if (vote==='G'||vote==='N') {
      assert.equal(reading,null)
      continue
    }
    const j='BU'.indexOf(vote.at(-1))
    assert.equal(reading.key,'BU'[j])
    assert.equal(reading.arrival,reading.value+d)
    assert.equal(reading.decision,decision(masks[j][stamps[j].indexOf(reading.value)]))
    const text=explain([trial[i]])
    assert.equal(text.match(/Geöffnet wurde/g).length,1)
    if (reading.decision==='?') {
      const evidence=t=>j===0?possible(reading.arrival,t):possible(t,reading.arrival)
      assert.equal(reading.first,stamps[1-j][0]+d)
      assert.equal(reading.last,stamps[1-j].at(-1)+d)
      assert.ok(evidence(reading.first) && !evidence(reading.last))
      assert.match(text,/klappt es.*scheitert es/)
    }
  }
}
assert.equal(total,6000000)
assert.deepEqual(result.map(r=>r.reading?.decision??null),[null,'N','G',null,'G','?'])
const printed=run(votes+'\nU U U U U U\n')
assert.equal(printed.status,0,printed.stderr)
assert.ok(printed.stdout.endsWith(explain(result)+'\n'))
assert.equal(printed.stdout.match(/Geöffnet wurde/g).length,4)
console.log({pairs:total,inspectionGroups:rows.length*2*1000,answers:result.map(r=>r.answer)})
