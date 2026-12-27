'use strict'
const assert = require('node:assert/strict')
const {enumerate} = require('./path-reference.js')
const {timedNetwork} = require('./journey.js')
const makeGraph = require('./graph.js')
const {experiment} = require('./departures.js')

const clock = {day:0,start:79196,wet:false,flip:null,closedWays:new Set()}
function audit(data,queries) {
  const net = timedNetwork(data,makeGraph)
  const tally = {queries:0,paths:0,unreachable:0,ties:0,maxError:0}
  for (const [from,to,change,offset] of queries) {
    const options = {...clock,...change}
    const all = enumerate(data,from,to,options,offset)
    const result = net.leg(from,to,options,offset)
    tally.queries++
    tally.paths+=all.length
    if (!all.length) {
      tally.unreachable++
      assert.equal(result,null)
      continue
    }
    const best = all.filter(p=>Math.abs(p.seconds-all[0].seconds)<1e-7)
    if (best.length>1) tally.ties++
    assert.ok(result)
    const error = Math.abs(result.seconds-all[0].seconds)
    tally.maxError=Math.max(error,tally.maxError)
    assert.ok(error<1e-7,JSON.stringify({from,to,options,offset,error}))
    const sections = result.steps.map(step=>step.arc.edge)
    assert.ok(best.some(p=>Math.abs(p.meters-result.meters)<1e-7 &&
      JSON.stringify(sections)===JSON.stringify(p.sections)),'Not a minimizing path')
  }
  return tally
}

function road(a,b,id,meters,base,reverse=-1,condition) {
  return [a,b,id,'test','residential',base,reverse,
    condition ? {'maxspeed:conditional':condition} : {},meters,[]]
}

function synthetic() {
  const data = {nodes:Array.from({length:6},()=>[]),edges:[
    road(0,1,1,60,36,36,'18 @ (22:00-06:00)'),
    road(0,2,2,60,36,36,'18 @ wet'),
    road(1,3,3,45,36,0), road(2,3,4,45,36,36),
    road(3,4,5,120,54,18,'18 @ (Mo-Fr 00:00-07:00)'),
    road(1,2,6,12,24,24), road(1,4,7,5,0,0),
    road(4,5,8,47,30,30,'30 @ (00:00-06:00,22:00-24:00)'),
    road(1,3,9,45,36), road(4,0,10,99,27,-1)
  ]}
  data.edges[5][7]['maxspeed:backward:conditional']='12 @ wet'
  const queries = []
  for (const [start,day] of [[79196,0],[21596,6],[86396,4],[86396,6],[25196,1],[43200,5]])
    for (const flip of [null,5]) for (const wet of [false,true])
      for (const blocked of [[],[1],[2,5],[3,4,9]]) for (const offset of [0,3.625])
        for (let a=0;a<6;a++) for (let b=0;b<6;b++)
          queries.push([a,b,{day,start,flip,wet,closedWays:new Set(blocked)},offset])
  const result = audit(data,queries)
  assert.ok(result.unreachable && result.ties)
  assert.throws(()=>enumerate({nodes:Array(10),edges:[]},0,1,clock),RangeError)
  assert.throws(()=>enumerate(data,0,1,{...clock,start:null}),RangeError)
  // The split interval is unsupported. Closing the two outbound ways
  // leaves only an incoming edge, so neither query can be routed.
  assert.equal(enumerate(data,4,5,clock).length,0)
  assert.equal(enumerate(data,0,1,{...clock,closedWays:new Set([1,2])}).length,0)
  return result
}

function reserveExample() {
  const data = {nodes:[[],[],[],[]],edges:[
    road(0,1,10,1200,90),road(0,2,11,300,30),road(2,1,12,300,30),road(1,3,13,200,30)
  ]}
  const plan = {from:0,to:3,start:43200,day:0,wet:false,flip:null,closures:[],
    capacityKWh:50,initialKWh:4.2,targetKWh:5,reserveKWh:4,whPerKm:200,queueSeconds:0,
    curve:[[1,60]],stop:{kind:'synthetic-connector',node:1,powerKW:40,eachWayMeters:50,eachWaySeconds:10}}
  const result = experiment(data).simulate(plan)
  assert.equal(result.reason,'reserve-before-charge')
  const paths = enumerate(data,0,1,{...clock,start:plan.start}).map(p=>({
    ...p,arrivalKWh:4.2-(p.meters+50)*0.0002}))
  assert.equal(paths.length,2)
  assert.ok(paths[0].arrivalKWh<4 && paths[1].arrivalKWh>4)
  const retry = experiment(data).simulate({...plan,closures:[10]})
  assert.equal(retry.status,'modeled')
  assert.deepEqual(retry.inbound.sections,paths[1].sections)
  assert.ok(Math.abs(retry.atDockKWh-paths[1].arrivalKWh)<1e-9)
  return {paths,retrySeconds:retry.seconds}
}

if (require.main===module) console.log(JSON.stringify({synthetic:synthetic(),reserve:reserveExample()},null,2))
module.exports={audit}
