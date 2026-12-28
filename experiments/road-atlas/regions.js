'use strict'
// Snapshot-specific adapters. A Basel way never becomes an arc in the Freiburg graph.
const freiburgPairs = [
  [649,88,'Merzhauser Straße'],
  [317,363,'Kronenstraße'],
  [426,505,'Eschholzstraße'],
  [105,788,'Helligestraße']
]

function freiburgModel(data, makeGraph) {
  if (data.schema!=='freiburg-directed-v1' || data.source?.country!=='DE' ||
      data.source?.sha256!=='e973d279de2803b13037b9e87132be72f28a22d8f9c9bbef79d73093772b1849' ||
      data.source?.snapshot!=='2026-09-13' || !data.nodes || !data.edges)
    throw Error('Unexpected Freiburg snapshot or schema')
  const baseline=makeGraph(data)
  const paths=data.edges.map(e=>[data.nodes[e[0]],...e[9],data.nodes[e[1]]])

  function quality(direction) {
    if (!direction.allowed) return 'blocked'
    if (direction.rule.kind==='unresolved') return 'unknown'
    if (direction.sourceEvidence==='assumed') return 'missing'
    return 'value'
  }

  function run(pair,settings) {
    const [from,to]=freiburgPairs[pair]
    const counts={value:0,missing:0,unknown:0,blocked:0,active:0}
    const sections=data.edges.map((_,i)=>baseline.inspect(i,settings))
    const edges=sections.map((s,i)=>{
      const copy=data.edges[i].slice()
      for (const [j,d] of [s.forward,s.backward].entries()) {
        const status=quality(d)
        counts[status]++
        if (d.allowed && d.rule.active) counts.active++
        if (status!=='value') copy[5+j]=-1
      }
      return copy
    })
    const filtered=makeGraph({nodes:data.nodes,edges})
    const strict=filtered.route(from,to,settings)
    const fallback=baseline.route(from,to,settings)
    const exceptions={unknown:0,missing:0}
    const highlights=[]
    for (const leg of fallback?.steps||[]) {
      const section=sections[leg.edge]
      const d=leg.from===section.from ? section.forward : section.backward
      const status=quality(d)
      if (status!=='value') exceptions[status]++
      if (status!=='value' || d.rule.raw) highlights.push(leg.edge)
    }
    highlights.sort((a,b)=>{
      const uncertain=i=>[sections[i].forward,sections[i].backward].some(d=>quality(d)==='unknown')
      return Number(uncertain(b))-Number(uncertain(a))
    })
    return {from,to,strict,fallback,exceptions,highlights,sections,counts}
  }
  return {paths,quality,run}
}

function baselInventory(data) {
  if (data.schema!=='basel-inventory-v1' || data.source?.country!=='CH' ||
      data.source?.sha256!=='44176ac7aee8620c1b1ef8197b28629386c02bb943ca9226dc9570a259614a9b' ||
      data.source?.snapshot!==null || !data.ways || data.nodes || data.edges)
    throw Error('Unexpected Basel snapshot or schema')
  const rows=data.ways.map(([way,name,road,raw],index)=>({
    way,name,road,raw,index,category:['20','30','50'].includes(raw)?raw:'unknown',
    direction:null,condition:null
  }))
  const counts={20:0,30:0,50:0,unknown:0}
  for (const row of rows) counts[row.category]++
  return {rows,counts,paths:data.ways.map(row=>row[4])}
}
if (typeof module!=='undefined') module.exports={freiburgModel,baselInventory,freiburgPairs}
