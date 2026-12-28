'use strict'
// Offline acceptance checks. Run with node experiments/road-atlas/check.js.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const makeGraph = require('./graph.js')
const read = name => fs.readFileSync(path.join(__dirname, name), 'utf8')
const day = {hour: 12, weekday: true, wet: false}
const close = (actual, expected, label) =>
  assert.ok(Math.abs(actual - expected) < 1e-7, `${label}: ${actual} vs ${expected}`)

function fixture(a, b, way, f, r, meters, tags = {}, road = 'secondary') {
  return [a, b, way, 'Test', road, f, r, tags, meters, []]
}

// Disconnected vertex, one-way approaches, asymmetric return speed,
// consecutive pieces of one OSM way and a competing slower direct path.
const small = makeGraph({
  nodes: [[0, 0], [1, 0], [2, 0], [3, 0], [4, 0]],
  edges: [
    fixture(0, 1, 10, 60, -1, 1000),
    fixture(1, 2, 10, 60, -1, 1000),
    fixture(0, 2, 20, 40, -1, 2000),
    fixture(2, 3, 30, 30, 60, 1000)
  ]
})
assert.equal(small.route(3, 0, day), null)
assert.equal(small.route(0, 4, day), null)
assert.deepEqual(small.route(4, 4, day), {seconds: 0, meters: 0, steps: []})
assert.equal(small.route(3, 2, day).seconds, 60)
assert.equal(small.route(0, 3, day).seconds, 240)
assert.equal(small.route(0, 3, {...day, way: 10, limit: 0}).seconds, 300)
assert.equal(small.route(1, 2, {...day, way: 10, limit: 0}), null)
assert.equal(small.route(0, 3, {...day, way: 30, limit: 0}), null)
assert.equal(small.route(0, 3, {...day, way: 10, limit: 50}).seconds, 264)
assert.equal(small.route(0, 3, {...day, way: 30, limit: 50}).seconds, 240)

function speed(tags, changes, reverse = false, base = 50, road) {
  const edge = fixture(0, 1, 12, base, base, 1000, tags, road)
  const g = makeGraph({nodes: [[0, 0], [1, 0]], edges: [edge]})
  return g.route(+reverse, +!reverse, {...day, ...changes}).steps[0]
}
const night = {'maxspeed:conditional': '30 @ (22:00-06:00)'}
for (const [hour, expected] of [[0, 30], [5, 30], [6, 50], [21, 50], [22, 30], [23, 30]]) {
  assert.equal(speed(night, {hour}).kmh, expected)
}
const school = '30 @ (Mo-Fr 07:00-17:00)'
for (const [hour, weekday, expected] of [[6, true, 50], [7, true, 30], [16, true, 30],
                                        [17, true, 50], [9, false, 50]]) {
  assert.equal(speed({'maxspeed:conditional': school}, {hour, weekday}).kmh, expected)
}
for (const reverse of [false, true]) {
  const key = reverse ? 'maxspeed:backward:conditional' : 'maxspeed:forward:conditional'
  const tags = {[key]: school, 'maxspeed:conditional': '40 @ wet'}
  assert.equal(speed(tags, {wet: true}, reverse).kmh, 30)
  assert.equal(speed(tags, {wet: true}, !reverse).kmh, 40)
}
const rain = {'maxspeed:conditional': '50 @ wet'}
assert.equal(speed(rain, {}, false, 0).evidence, 'assumed')
assert.equal(speed(rain, {wet: true}, false, 0).kmh, 50)
assert.equal(speed(rain, {wet: true}, false, 80).evidence, 'wet')
assert.equal(speed(rain, {wet: false}, false, 80).kmh, 80)
assert.equal(speed(rain, {wet: true, way: 12, limit: 20}, false, 80).kmh, 20)
assert.equal(speed({}, {}, false, 0, 'living_street').kmh, 7)
assert.equal(speed({'maxspeed:conditional': '30 @ (hgv AND maxweight>7.5)'}, {}).evidence, 'unresolved')

// Parse only the two literal data blocks. No browser APIs or JavaScript evaluation.
const region = JSON.parse(read('karlsruhe.js').trim().replace(/^const region\s*=\s*/, '').replace(/;$/, ''))
const presets = JSON.parse(read('atlas.js').match(/^const pairs\s*=\s*(\[.*\])/m)[1])
assert.equal(presets.length, 4)
const {nodes, edges} = region
const graph = makeGraph(region)

// The extract has a small, known vocabulary. Keep it explicit so that new
// conditions fail this check until their expected behavior has been reviewed.
function expectedSpeed(edge, reverse, cfg) {
  let value = edge[reverse ? 6 : 5]
  if (value < 0 || (cfg.way === edge[2] && cfg.limit === 0)) return null
  if (value === 0) value = edge[4] === 'living_street' ? 7 : 30
  const tags = edge[7]
  const tag = tags[reverse ? 'maxspeed:backward:conditional' : 'maxspeed:forward:conditional']
           ?? tags['maxspeed:conditional']
  switch (tag) {
    case undefined:
    case '30 @ (hgv AND maxweight>7.5)': break
    case '50 @ wet': if (cfg.wet) value = 50; break
    case '100 @ wet': if (cfg.wet) value = 100; break
    case '30 @ (22:00-06:00)': if (cfg.hour < 6 || cfg.hour >= 22) value = 30; break
    case '30 @ (Mo-Fr 07:00-15:00)':
    case '30 @ (Mo-Fr 07:00-17:00)':
    case '30 @ (Mo-Fr 07:00-18:00)':
      if (cfg.weekday && cfg.hour >= 7 && cfg.hour < +tag.slice(-6, -4)) value = 30
      break
    default: assert.fail('Unreviewed condition ' + tag)
  }
  return cfg.way === edge[2] ? Math.min(value, cfg.limit) : value
}

// Include real conditional segments even when all shortest paths bypass them.
let conditionalChecks = 0
for (const [i, edge] of edges.entries()) {
  if (!Object.keys(edge[7]).length) continue
  for (const reverse of [false, true]) {
    const speed = edge[reverse ? 6 : 5]
    if (speed < 0) continue
    for (let hour = 0; hour < 24; hour++) {
      for (const weekday of [false, true]) {
        for (const wet of [false, true]) {
          const cfg = {hour, weekday, wet}
          const actual = graph.evaluate(i, speed, cfg, reverse ? 'backward' : 'forward')
          const inspected = graph.inspect(i, cfg)[reverse ? 'backward' : 'forward']
          assert.equal(inspected.kmh, actual.kmh)
          assert.equal(inspected.sourceEvidence, actual.evidence)
          assert.equal(actual.kmh, expectedSpeed(edge, reverse, cfg),
                       JSON.stringify({way: edge[2], reverse, cfg}))
          conditionalChecks++
        }
      }
    }
  }
}
assert.ok(conditionalChecks > 0)

// Label-correcting FIFO relaxation to exhaustion, independent of graph.js's
// Dijkstra heap, evaluator, adjacency construction and early exit.
const arcs = nodes.map(() => [])
for (const edge of edges) {
  const [a, b] = edge
  assert.ok(Number.isFinite(edge[8]) && edge[8] > 0)
  if (edge[5] >= 0) arcs[a].push([b, edge, false])
  if (edge[6] >= 0) arcs[b].push([a, edge, true])
}
function reference(from, to, cfg) {
  const dist = new Float64Array(nodes.length).fill(Infinity)
  const pending = new Uint8Array(nodes.length)
  const fifo = [from]
  dist[from] = 0
  for (let i = 0; i < fifo.length; i++) {
    const a = fifo[i]
    pending[a] = 0
    for (const [b, edge, reverse] of arcs[a]) {
      const kmh = expectedSpeed(edge, reverse, cfg)
      if (kmh === null) continue
      const seconds = dist[a] + (edge[8] / 1000) / kmh * 3600
      if (seconds < dist[b]) {
        dist[b] = seconds
        if (!pending[b]) {
          pending[b] = 1
          fifo.push(b)
        }
      }
    }
  }
  return dist[to]
}

let comparisons = 0, closures = 0
function checkRoute(from, to, cfg) {
  const result = graph.route(from, to, cfg)
  const expected = reference(from, to, cfg)
  comparisons++
  if (!Number.isFinite(expected)) {
    assert.equal(result, null)
    return null
  }
  assert.ok(result)
  close(result.seconds, expected, JSON.stringify({from, to, cfg}))
  let location = from, meters = 0, elapsed = 0
  for (const step of result.steps) {
    const edge = edges[step.edge]
    const reverse = edge[1] === location
    assert.equal(step.from, location)
    assert.equal(edge[reverse ? 1 : 0], location)
    assert.equal(edge[reverse ? 0 : 1], step.to)
    assert.equal(step.kmh, expectedSpeed(edge, reverse, cfg))
    assert.ok(step.kmh > 0)
    meters += edge[8]
    elapsed += edge[8] * 3.6 / step.kmh
    location = step.to
  }
  assert.equal(location, to)
  close(result.meters, meters, 'distance')
  close(result.seconds, elapsed, 'step duration')
  return result
}

function nearest(x, y) {
  const id = graph.nearest(x, y)
  const distance = i => Math.hypot(nodes[i][0] - x, nodes[i][1] - y)
  assert.ok(arcs[id].length)
  assert.ok(arcs.every((out, i) => !out.length || distance(i) >= distance(id)))
  return id
}

for (const [x, y, u, v] of presets) {
  const from = nearest(x, y), to = nearest(u, v)
  assert.notEqual(from, to)
  for (const cfg of [day, {...day, hour: 23}, {...day, wet: true}, {...day, weekday: false}]) {
    const baseline = checkRoute(from, to, cfg)
    assert.ok(baseline?.steps.length)
    const ways = baseline.steps.map(s => edges[s.edge])
    const longest = ways.reduce((a, b) => a[8] > b[8] ? a : b)
    for (const limit of [0, 20, 30, 50]) {
      const constrained = checkRoute(from, to, {...cfg, way: longest[2], limit})
      if (limit === 0) closures++
      else assert.ok(constrained)
      if (constrained) assert.ok(constrained.seconds + 1e-7 >= baseline.seconds)
    }
  }
}
console.log(`PASS: directional, time, weather and reachability fixtures. ${conditionalChecks} conditional speed checks. ${comparisons} independent route comparisons across ${presets.length} Karlsruhe presets, including ${closures} closures.`)

// Evidence parity and transport checks for the isolated atlas.
const trace = require('./trace.js')
const directional = edges.map((e,i)=>[e,i]).filter(([e])=>
  !e[7]['maxspeed:conditional'] && (e[7]['maxspeed:forward:conditional'] || e[7]['maxspeed:backward:conditional']))
assert.deepEqual(directional.map(([e])=>e[2]),[1026124744,1026124745])
for(const [e,i] of directional){
  const restricted=e[2]===1026124744?'backward':'forward'
  const other=restricted==='forward'?'backward':'forward'
  for(const [hour,minute,weekday,active] of [[6,59,true,false],[7,0,true,true],[16,59,true,true],
    [17,0,true,false],[9,0,false,false]]){
    const settings={...day,hour,minute,weekday}
    const report=graph.inspect(i,settings)
    assert.equal(report[restricted].rule.active,active)
    assert.equal(report[restricted].rule.source,'maxspeed:'+restricted+':conditional')
    assert.equal(report[restricted].kmh,active?30:50)
    assert.equal(report[other].kmh,50)
    assert.equal(report[other].rule.kind,'none')
    const capped=graph.inspect(i,{...settings,way:e[2],limit:20})
    assert.equal(capped[restricted].beforeKmh,active?30:50)
    assert.equal(capped[restricted].kmh,20)
    const closed=graph.inspect(i,{...settings,way:e[2],limit:0})
    assert.equal(closed[restricted].kmh,null)
    assert.equal(closed[restricted].rule.active,active)
  }
}
const one = (tags,f=0,r=50,road='primary') => makeGraph({
  nodes:[[0,0],[1,1]],edges:[fixture(0,1,1,f,r,1,tags,road)]
})
const unresolved=one({'maxspeed:conditional':'30 @ (hgv AND maxweight>7.5)'},0,-1,'living_street').inspect(0,day)
assert.equal(unresolved.backward.evidence,'forbidden')
assert.equal(unresolved.backward.kmh,null)
assert.equal(unresolved.forward.rule.kind,'unresolved')
assert.equal(unresolved.forward.assumed,true)
assert.equal(unresolved.forward.fallbackKmh,7)
const mixed=one({'maxspeed:conditional':'50 @ wet','maxspeed:forward:conditional':'20 @ (22:15-06:45)'})
for(const [hour,minute,active] of [[22,14,false],[22,15,true],[6,44,true],[6,45,false]]){
  const r=mixed.inspect(0,{hour,minute,wet:true})
  assert.equal(r.forward.rule.active,active)
  assert.equal(r.forward.rule.overnight,true)
  assert.equal(r.forward.kmh,active?20:30)
  assert.equal(r.backward.kmh,50)
}
for (const raw of ['80 @ (25:00-03:00)','0 @ wet','30 @ (Mo-Fr 22:00-06:00)']){
  assert.equal(one({'maxspeed:conditional':raw}).inspect(0,day).forward.rule.kind,'unresolved')
}
let exported=0
for(const [x,y,u,v] of presets){
  const from=nearest(x,y),to=nearest(u,v)
  const normal=graph.route(from,to,day)
  const focus=normal.steps[0].edge
  const settings={...day,way:edges[focus][2],limit:20}
  const updated=graph.route(from,to,settings)
  const before=JSON.stringify(edges[focus])
  const file=JSON.parse(JSON.stringify(trace(region,graph,{from,to,normal,updated,settings,focus})))
  assert.equal(file.type,'FeatureCollection')
  assert.equal(file.source.sourceDatabaseSha256,region.sha256)
  assert.equal(file.inspected.way,settings.way)
  assert.equal(JSON.stringify(edges[focus]),before)
  assert.equal(file.features.length,normal.steps.length+updated.steps.length)
  for(const [journey,path] of [['baseline',normal],['scenario',updated]]){
    let elapsed=0,meters=0,last
    const features=file.features.filter(f=>f.properties.journey===journey)
    assert.equal(features.length,path.steps.length)
    features.forEach(({geometry,properties:p},i)=>{
      const step=path.steps[i]
      const e=edges[step.edge]
      assert.equal(p.sequence,i+1)
      assert.equal(p.direction,step.from===e[0]?'forward':'backward')
      assert.equal(p.kmh,step.kmh)
      assert.equal(geometry.coordinates.length,e[9].length+2)
      if(last)assert.deepEqual(geometry.coordinates[0],last)
      last=geometry.coordinates.at(-1)
      for(const [at,n] of [[0,step.from],[-1,step.to]]){
        const [lon,lat]=geometry.coordinates.at(at)
        assert.ok(Math.abs((lon-8.41)*73000-nodes[n][0])<0.01)
        assert.ok(Math.abs((49-lat)*111200-nodes[n][1])<0.01)
      }
      close(p.startSeconds,elapsed,'elapsed')
      close(p.startMeters,meters,'traveled')
      elapsed+=p.seconds
      meters+=p.meters
      close(p.endSeconds,elapsed,'end seconds')
      exported++
    })
    close(elapsed,path.seconds,'route seconds')
    close(meters,path.meters,'route meters')
  }
}
const empty=trace(region,graph,{from:0,to:0,normal:graph.route(0,0,day),updated:null,settings:day})
assert.equal(empty.journeys.baseline.reachable,true)
assert.equal(empty.journeys.scenario.reachable,false)
assert.deepEqual(empty.features,[])
console.log('PASS: both Kanalweg directions, minute boundaries, unresolved and blocked cases, '+exported+' ordered GeoJSON sections.')
