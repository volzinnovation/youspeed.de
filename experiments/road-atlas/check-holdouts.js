'use strict'
// Freeze the experiment before looking at outcomes. These are new local
// queries on existing regions, not unseen geographies or a routing product.
const fs = require('node:fs')
const path = require('node:path')
const {createHash} = require('node:crypto')
const assert = require('node:assert/strict')
const {freiburgModel,baselInventory,freiburgPairs} = require('./regions.js')
const {audit} = require('./check-reference.js')
const hash = bytes=>createHash('sha256').update(bytes).digest('hex')
const pins = {
  'path-reference':'1ae6596d73be253e4ea7910d8f03bd91f3881ee27bc8f7f10d69ae6dcffb79e6',
  freiburg:'24745f05b37656f8d71114126c848d36649b58ef97f795723c42e7144f97c7eb',
  basel:'e80424484f4d922c89590027214bd94a9a75c1d382aba840479e2f4d6b0494f5'
}
function pinned(name) {
  const raw = fs.readFileSync(path.join(__dirname,name+'.js'))
  assert.equal(hash(raw),pins[name])
  return raw.toString()
}
function snapshot(name) {
  const raw = pinned(name).trim(), prefix = 'const '+name+' = '
  assert.ok(raw.startsWith(prefix))
  return JSON.parse(raw.slice(prefix.length).replace(/;$/,''))
}

// Choose by evidence stratum and immutable row number only. Never select by
// query result. Remove previous example endpoints even from intermediate hops.
const excluded = new Set(freiburgPairs.flatMap(p=>p.slice(0,2)))
function group(row) {
  const conditions = Object.entries(row[7]).filter(([k])=>k.endsWith(':conditional'))
  if (conditions.length) return conditions.some(([,s])=>s.includes(','))?'split':'condition'
  return row[5]===0 || row[6]===0 ? 'missing' : 'ordinary'
}

function sample(data) {
  const rows = data.edges.map((row,i)=>({row,i,id:hash('held-out/DE/'+i)}))
    .filter(({row:[a,b]})=>!excluded.has(a)&&!excluded.has(b)&&a!==b)
  const seeds = rows.slice().sort((a,b)=>a.id<b.id?-1:1)
  const tests = []
  for (const kind of ['ordinary','condition','split','missing']) {
    const chosen = seeds.filter(x=>group(x.row)===kind).slice(0,4)
    assert.equal(chosen.length,4)
    for (const {row,i} of chosen) {
      const nodes = new Set(row.slice(0,2))
      for (const node of nodes) {
        for (const {row:[u,v]} of rows) {
          if (nodes.size===8) break
          if (u===node || v===node) {nodes.add(u);nodes.add(v)}
        }
      }
      const ids = [...nodes]
      const edges = rows.filter(({row:[a,b]})=>nodes.has(a)&&nodes.has(b))
        .map(({row:[a,b,...rest]})=>[ids.indexOf(a),ids.indexOf(b),...rest])
      tests.push({kind,i,way:row[2],ids,data:{nodes:ids.map(n=>data.nodes[n]),edges}})
    }
  }
  return tests
}

function heldOut() {
  pinned('path-reference')
  const de = snapshot('freiburg'), ch = snapshot('basel')
  const makeGraph = require('./graph.js')
  freiburgModel(de,makeGraph)
  assert.throws(()=>freiburgModel(ch,makeGraph))
  assert.throws(()=>baselInventory(de))
  const swiss = baselInventory(ch)
  assert.equal(swiss.rows.length,379)
  assert.equal(ch.source.snapshot,null)
  for (const r of swiss.rows) {
    assert.equal(r.direction,null)
    assert.equal(r.condition,null)
    assert.equal(r.category,/^(20|30|50)$/.test(r.raw)?r.raw:'unknown')
  }
  assert.equal(swiss.counts.unknown,30)
  assert.equal(swiss.run,undefined)
  const german = sample(de).map(({data,kind,i,ids,way})=>{
    const queries = []
    for (const [day,start] of [[0,79197],[6,21597],[4,86397],[6,86397],[2,25197]])
      for (const offset of [0,4.25]) for (const closedWays of [new Set(),new Set([way])])
        for (let a=0;a<ids.length;a++) for (let b=0;b<ids.length;b++) {
          if (a!==b) queries.push([a,b,{day,start,closedWays},offset])
        }
    return {seed:i,kind,ids,...audit(data,queries)}
  })
  return {pins,attribution:de.source.attribution,clock:'Local fixed days, Monday 0. No DST.',
    basel:{source:ch.source,inventory:swiss.counts,verdict:'abstain',reason:'No direction or condition data'},
    freiburg:{source:de.source,strict:true,windows:german,
      totals:Object.fromEntries(['queries','paths','unreachable','ties'].map(k=>[k,german.reduce((n,r)=>n+r[k],0)])),
      maxError:Math.max(...german.map(r=>r.maxError))}}
}
if (require.main===module) console.log(JSON.stringify(heldOut(),null,2))

module.exports={sample,snapshot}
