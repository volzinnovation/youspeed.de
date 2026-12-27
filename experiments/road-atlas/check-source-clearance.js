'use strict'
const assert=require('node:assert/strict')
const { createHash }=require('node:crypto')
const { execFileSync }=require('node:child_process')
const { join }=require('node:path')
const { createReplay,projection }=require('./source-clearance.js')
const fixture=require('./source-clearance.json')
const bodies=require('./fleet-samples.js')
const { plan }=require('./incident.js').loadStudy()
const replay=createReplay()
const result=replay(fixture)
const at=age=>result.history.find(row=>row.age===age)
const close=(a,b)=>assert.ok(Math.abs(a-b)<1e-8,a+' vs '+b)
assert.equal(at(74).selected,'Mitte')
assert.deepEqual(at(75),{age:75,selected:null,reason:'withdrawn-basis'})
assert.deepEqual(at(76),{age:76,selected:null,reason:'awaiting-evidence'})
assert.deepEqual(at(78),{age:78,selected:null,reason:'awaiting-clearance'})
assert.equal(at(79).reason,'upstream-overlap')
assert.equal(at(79).selected,null)
const [,middle,east]=at(79).alternatives
assert.equal(middle.uncertaintyS,129)
close(east.arrivalS[0]-middle.arrivalS[1],27.192)
assert.equal(at(100).reason,'upstream-missing-evidence')
assert.equal(at(100).alternatives[1].reason,'insufficient')
assert.equal(at(110).alternatives[1].reason,'outage')
assert.equal(at(110).selected,'Ost')
assert.equal(at(564).selected,'Ost')
assert.equal(at(565).alternatives[2].reason,'stale-at-dock')
assert.equal(at(565).selected,null)
assert.deepEqual(at(901),{age:901,selected:null,reason:'stale-at-start'})

// No later arrival or permission decision can change an earlier comparison.
for (const row of result.history) {
  const age=row.age, arrived=m=>m.received<=age
  const timing={...fixture.timing,queries:[age],messages:fixture.timing.messages.filter(arrived).reverse()}
  const clearances=fixture.clearances.filter(arrived).reverse()
  const withdrawnAtS={...fixture.withdrawnAtS,'sim:two':age>=75?75:null}
  const partial={...fixture,timing,withdrawnAtS,clearances:[...clearances,...clearances]}
  assert.deepEqual(replay(partial).history,[row])
}

function single(age,patch) {
  const input={...fixture,...patch}
  return replay({...input,timing:{...input.timing,queries:[age]}}).history[0]
}
// Even perfectly identical outage rows cannot prove which sources were
// authorized when the comparison ran. Wait for the replacement clearance.
assert.deepEqual(projection('outage',21,'both'),projection('outage',21,'one-only'))
const unchanged={
  timing:{...fixture.timing,messages:fixture.timing.messages.map(m=>
    m.source==='feed'?{...m,value:'outage'}:m)},
  clearances:fixture.clearances.map(c=>({...c,case:'outage'}))
}
assert.equal(single(74,unchanged).selected,'Ost')
assert.deepEqual(single(75,unchanged),{age:75,selected:null,reason:'withdrawn-basis'})
assert.deepEqual(single(78,unchanged),{age:78,selected:null,reason:'awaiting-clearance'})
assert.equal(single(79,unchanged).selected,'Ost')
for (const [source,reason] of [['sim:one','missing-primary-permission'],
    ['sim:catalog','missing-reference-permission']]) {
  const patch={withdrawnAtS:{...fixture.withdrawnAtS,[source]:110}}
  assert.deepEqual(single(109,patch),single(109,{}))
  for (const age of [110,111,564]) assert.deepEqual(single(age,patch),{age,selected:null,reason})
}
const approval=fixture.clearances.at(-1)
for (const change of [{case:'silence'},{energyKWh:30},{basis:'both'}]) {
  const other={...approval,...change}
  assert.deepEqual(single(110,{clearances:[other]}),{age:110,selected:null,reason:'wrong-basis'})
  const late={clearances:[{...other,received:111},approval]}
  assert.equal(single(110,late).selected,'Ost')
  assert.deepEqual(single(111,late),{age:111,selected:null,reason:'conflicting-clearance'})
}
assert.equal(single(75,{clearances:[{...fixture.clearances[0],basis:'one-only',received:75}]}).reason,
  'withdrawn-basis')
assert.equal(single(79,{energyKWh:30,clearances:fixture.clearances.map(c=>({...c,energyKWh:30}))}).selected,'Mitte')

// A dry Sunday night here ends all road legs well before the speed change.
// Compare to the original 30 kWh fastest-leg runs, subtract only the 9 kWh
// difference at each power, then apply the independent W3 uncertainty.
let comparisons=0
for (const [name,body] of Object.entries(bodies)) {
  const {reason,ranking,alternatives}=body
  assert.deepEqual(projection(name,30,'both'),{reason,ranking,alternatives})
  for (const closed of [false,true]) for (const age of [60,523,524,542,543,564,565,625,626,900]) {
    const original=plan(body,age,closed)
    for (const basis of ['both','one-only']) for (const energyKWh of [21,30]) {
      const timing={...fixture.timing,schedule:[60],messages:[
        {issued:60,received:60,source:'feed',value:name},
        {issued:60,received:60,source:'road',value:closed?'closed':'open'}]}
      const clearances=[{issued:60,received:60,basis,case:name,energyKWh}]
      const withdrawnAtS={...fixture.withdrawnAtS,'sim:two':basis==='both'?null:60}
      const row=single(age,{timing,clearances,energyKWh,withdrawnAtS})
      const options=[]
      for (const [i,old] of original.alternatives.entries()) {
        const actual=row.alternatives[i]
        assert.equal(actual.stop,old.stop)
        if (!old.fast) {
          assert.deepEqual(actual,{stop:old.stop,reason:old.reason})
          continue
        }
        const min=old.min-(energyKWh===21?[540,180,270][i]:0)
        const max=min+(i===1 && name==='holiday'?(basis==='both'?65:129):0)
        close(actual.arrivalS[0],min)
        close(actual.arrivalS[1],max)
        options.push({min,max,stop:old.stop})
      }
      const blocked=!body.ranking.length || name==='holiday' && energyKWh===21 && basis==='one-only'
      const winners=options.filter(a=>options.every(b=>a===b || a.max<b.min))
      assert.equal(row.selected,blocked || options.length<2?null:winners[0]?.stop??null)
      comparisons++
    }
  }
}

for (const patch of [{extra:1},{synthetic:1},{energyKWh:22},{withdrawnAtS:{}},
    {withdrawnAtS:{...fixture.withdrawnAtS,'sim:one':-1}},{clearances:Array(257).fill(approval)}])
  assert.throws(()=>replay({...fixture,...patch}),RangeError)
for (const change of [{basis:'unknown'},{issued:112},{received:109},{case:'other'},{energyKWh:'21'},{extra:1}])
  assert.throws(()=>replay({...fixture,clearances:[{...approval,...change}]}),RangeError)

const cli=(file,args=[],input)=>execFileSync(process.execPath,[join(__dirname,file),...args],
  {input,encoding:'utf8',timeout:15000})
assert.deepEqual(JSON.parse(cli('source-clearance.js')),result)
assert.deepEqual(JSON.parse(cli('source-clearance.js',['--stdin'],JSON.stringify(fixture))),result)
assert.equal(createHash('sha256').update(cli('commitment.js')).digest('hex'),
  'b3281e4c2b57c4d078debbded4abf1f798bd5ff77d32879116a4b5ed7b7681cb')

// Optional read-only comparison with a trusted local W3 checkout.
if (process.argv[2]) {
  const reference=execFileSync('python3',['-B','-c',`
import json
from fleet import decide
from rights import Pilot
for name in ('holiday','outage','disruption','silence'):
    for energy in (21,30):
        for basis, lost in [('both',None),('one-only','sim:two'),
                            ('no-primary','sim:one'),('no-reference','sim:catalog')]:
            ledger = Pilot(withdrawals=[('DE',lost)] if lost else ())
            _, body = decide(ledger, dict(case=name, energy_kwh=energy, vehicle_kw=180))
            print(json.dumps([name,energy,basis,{k:body[k] for k in ('reason','ranking','alternatives')}]))
`],{cwd:process.argv[2],encoding:'utf8',timeout:15000})
  const lines=reference.trim().split('\n')
  assert.equal(lines.length,32)
  for (const [name,energy,basis,expected] of lines.map(JSON.parse)) {
    if (basis==='no-primary' || basis==='no-reference') {
      assert.deepEqual(expected.ranking,[])
      assert.equal(expected.reason,'missing_evidence')
      assert.equal(expected.alternatives.length,basis==='no-primary'?3:0)
      assert.ok(expected.alternatives.every(r=>r.state==='silence' && r.eligibility==='insufficient'))
    } else assert.deepEqual(projection(name,energy,basis),expected)
  }
  console.log('16 W3 projections and 16 no-permission controls matched')
}
console.log(comparisons,'route comparisons, permission changes and delayed clearances passed')
