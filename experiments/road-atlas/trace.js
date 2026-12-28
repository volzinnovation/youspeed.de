// Standalone GeoJSON for local review. Coordinates invert extract.py's rounded local projection.
function roadTrace(region,graph,{from,to,normal,updated,settings,focus}) {
  const {nodes,edges}=region
  const coordinates=([x,y])=>[+(8.41+x/73000).toFixed(7),+(49-y/111200).toFixed(7)]
  const features=[]
  const journeys={}
  for(const [journey,route] of [['baseline',normal],['scenario',updated]]) {
    journeys[journey]=route?{reachable:true,meters:route.meters,seconds:route.seconds,sections:route.steps.length}
      :{reachable:false,meters:null,seconds:null,sections:0}
    if(!route)continue
    let elapsed=0, traveled=0
    const config=journey==='baseline'?{...settings,way:null,limit:null}:settings
    route.steps.forEach((step,i)=>{
      const edge=edges[step.edge]
      const path=[nodes[edge[0]],...edge[9],nodes[edge[1]]]
      const reverse=step.from===edge[1]
      if(reverse)path.reverse()
      const info=graph.inspect(step.edge,config)
      const direction=reverse?'backward':'forward'
      const evidence=info[direction]
      if(evidence.kmh!==step.kmh)throw Error('Section speed and trace disagree')
      const seconds=edge[8]*3.6/step.kmh
      features.push({
        type:'Feature',id:journey+'-'+(i+1),
        geometry:{type:'LineString',coordinates:path.map(coordinates)},
        properties:{journey,sequence:i+1,edge:step.edge,way:edge[2],name:edge[3],road:edge[4],
          from:step.from,to:step.to,meters:edge[8],startMeters:traveled,seconds,
          startSeconds:elapsed,endSeconds:elapsed+seconds,tags:info.tags,...evidence}
      })
      elapsed+=seconds
      traveled+=edge[8]
    })
  }
  return {
    type:'FeatureCollection',schema:'karlsruhe-road-trace-v1',
    attribution:'© OpenStreetMap contributors · ODbL 1.0 · https://www.openstreetmap.org/copyright',
    source:{pbf:region.source,sourceDatabaseSha256:region.sha256,coordinates:'WGS 84, approximate inverse of 0.1 m local grid'},
    description:'Local simulation only. Frozen departure time. Windows include start and exclude end. No turn or access validation.',
    from,to,settings,inspected:focus===undefined?null:graph.inspect(focus,settings),journeys,features
  }
}
if(typeof module!=='undefined')module.exports=roadTrace
