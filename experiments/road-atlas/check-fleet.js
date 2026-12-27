'use strict'
const assert=require('node:assert/strict')
const {createHash}=require('node:crypto')
const {readFileSync}=require('node:fs')
const path=require('node:path')
const {execFileSync}=require('node:child_process')
const {study}=require('./fleet-routes.js')
const samples=require('./fleet-samples.js')
const read=name=>readFileSync(path.join(__dirname,name),'utf8')
const sha=name=>createHash('sha256').update(read(name)).digest('hex')
assert.equal(sha('karlsruhe.js'),'c90b0633fee6618c1629ba393d6ca18bf7669aa0f34bd4293ca4a02eacbb82d1')
assert.equal(sha('fleet-samples.js'),'9590a779c058247737bbc62df9d173e365eadc472eda08dec9e1f5ecd8b05215')
const roads=JSON.parse(read('karlsruhe.js').trim().replace(/^const region = /,'').replace(/;$/,''))
const plan=study(roads)
const close=(a,b)=>assert.ok(Math.abs(a-b)<1e-7,a+' vs '+b)
assert.throws(()=>study({...roads,sha256:'other'}))
if(process.argv[2]){
  for(const sample of Object.values(samples)){
    const raw=execFileSync('python3',['-B',process.argv[2],'--json'],{
      input:JSON.stringify(sample.request),encoding:'utf8',timeout:10000})
    assert.deepEqual(JSON.parse(raw),sample)
  }
  console.log('All four W3 response bodies match')
}

const expected={holiday:'Mitte',outage:'Ost',silence:null,disruption:null}
let comparisons=0
for(const [id,body] of Object.entries(samples)){
  for(const closure of [false,true])for(const age of [0,60,566,600,625,626,780,900,901,960]){
    const result=plan(body,age,closure)
    assert.equal(result.alternatives.length,3)
    if(age<=60)assert.equal(result.selected,expected[id])
    if(age>900)assert.ok(result.alternatives.every(r=>r.reason==='stale-at-start'))
    if(!body.ranking.length||age>=780)assert.equal(result.selected,null)
    for(const entry of result.alternatives){
      assert.ok(entry.reason && entry.reason!=='candidate')
      if(!entry.fast)continue
      const w=body.alternatives.find(r=>r.stop===entry.stop)
      assert.equal(w.eligibility,'free')
      assert.equal(entry.connector.kind,'synthetic-connector')
      assert.ok(entry.ageAtDock<=900)
      for(const [run,dwell] of [[entry.fast,w.nominal_s],[entry.slow,w.conservative_s]]){
        close(run.charge.addedKWh,30)
        close(run.resume-run.inbound.seconds,dwell)
        close(run.arrival,age+run.inbound.seconds+dwell+run.outbound.seconds)
        const distance=run.inbound.meters+run.outbound.meters+160
        close(run.finalKWh,48-distance*0.0002)
        for(const [leg,start,end] of [[run.inbound,2644,entry.connector.node],[run.outbound,entry.connector.node,6256]]){
          let at=start
          for(const index of leg.sections){
            const [a,b,way,,,forward,reverse]=roads.edges[index]
            if(closure)assert.notEqual(way,4818690)
            assert.ok((at===a&&forward>0)||(at===b&&reverse>0))
            at=at===a?b:a
          }
          assert.equal(at,end)
        }
      }
      assert.ok(entry.min<=entry.max)
      if(entry.reason==='later')
        assert.ok(entry.min>result.alternatives.find(r=>r.stop===result.selected).max)
    }
    comparisons++
  }
}
assert.equal(plan(samples.holiday,625).alternatives[1].reason,'selected')
assert.equal(plan(samples.holiday,626).alternatives[1].reason,'stale-at-dock')
assert.equal(plan(samples.outage).alternatives[1].reason,'outage')
assert.equal(plan(samples.disruption).alternatives[2].reason,'congestion')
assert.equal(plan(samples.silence).alternatives[1].reason,'insufficient')
for(const age of [null,NaN,-1,1.5,'1'])assert.equal(plan(samples.holiday,age).reason,'invalid-clock')
assert.equal(plan(samples.holiday,60,null).reason,'unknown-closure')
for(const change of [b=>b.synthetic=false,b=>b.alternatives.pop(),b=>b.alternatives[1].available_kw++,
  b=>b.ranking.reverse(),b=>b.as_of_exclusive='tomorrow',b=>b.alternatives[0].stop='Mitte']){
  const altered=structuredClone(samples.holiday)
  change(altered)
  assert.ok(plan(altered).alternatives.every(r=>r.reason==='invalid-feed'))
}
console.log(comparisons,'route comparisons, clock edges and malformed responses passed')
