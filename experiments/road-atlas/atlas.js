const $=id=>document.getElementById(id)
const graph=makeGraph(region), {edges,nodes}=region
const canvas=$('atlas'),ctx=canvas.getContext('2d')
const paths=edges.map(e=>[nodes[e[0]],...e[9],nodes[e[1]]])
const pairs=[[-3800,-1100,3500,100],[-2400,-1800,2400,-1000],[-1000,2920,-1000,-2200],[-2700,-790,2380,-1450]]
let from,to,selected,mode='edge',normal,updated,zoom=1,center=[0,-250],scale,w,h
function point([x,y]){return [w/2+(x-center[0])*scale,h/2+(y-center[1])*scale]}
function line(index){
  const coords=paths[index]
  ctx.moveTo(...point(coords[0]))
  for(let i=1;i<coords.length;i++)ctx.lineTo(...point(coords[i]))
}
function stroke(items,color,width){
  ctx.strokeStyle=color;ctx.lineWidth=width;ctx.beginPath()
  items.forEach(line);ctx.stroke()
}
const roads=[[],[],[]]
edges.forEach((e,i)=>roads[['trunk','primary'].includes(e[4])?2:['secondary','tertiary'].includes(e[4])?1:0].push(i))
function draw(){
  const ratio=Math.min(2,window.devicePixelRatio||1)
  w=canvas.clientWidth;h=canvas.clientHeight
  canvas.width=w*ratio;canvas.height=h*ratio
  ctx.scale(ratio,ratio)
  scale=zoom*Math.min((w-32)/10300,(h-100)/9550)
  ctx.lineCap=ctx.lineJoin='round'
  stroke(roads[0],'#263e48',.9);stroke(roads[1],'#425864',1.45);stroke(roads[2],'#607481',2)
  for(const [name,x,y] of [['WESTSTADT',-2250,-110],['DURLACH',3800,1100],['SÜDSTADT',-180,920],['WEIHERFELD',-1100,3150],['OSTSTADT',1400,-1200],['NORDSTADT',-1410,-2940]]){
    ctx.textAlign='center';ctx.font='600 11px system-ui';ctx.fillStyle='#9bb5bd';ctx.fillText(name,...point([x,y]))
  }
  if(normal)stroke(normal.steps.map(p=>p.edge),'#ffc776',7)
  if(updated)stroke(updated.steps.map(p=>p.edge),'#79ebd3',3.6)
  if(selected!==undefined&&$('road').value!=='-1'){
    const ids=[]
    edges.forEach((e,i)=>{if(e[2]===edges[selected][2])ids.push(i)})
    stroke(ids,'#ff7164',6)
  }
  for(const [name,index] of [['A',from],['B',to]]){
    const [x,y]=point(nodes[index])
    ctx.fillStyle='#f9fff9';ctx.beginPath();ctx.arc(x,y,12,0,Math.PI*2);ctx.fill()
    ctx.textAlign='center';ctx.fillStyle='#132630';ctx.font='bold 14px system-ui';ctx.fillText(name,x,y+5)
  }
}
const time=s=>Math.floor(Math.round(s)/60)+':'+String(Math.round(s)%60).padStart(2,'0')+' min'
const km=m=>(m/1000).toLocaleString('de-DE',{minimumFractionDigits:2,maximumFractionDigits:2})+' km'
function compute(){
  const config={hour:+$('hour').value,wet:$('wet').checked,weekday:$('weekday').checked}
  $('clock').textContent=String(config.hour).padStart(2,'0')+':00'
  normal=graph.route(from,to,config)
  if(selected===undefined&&normal?.steps.length){
    selected=normal.steps.reduce((a,b)=>edges[a.edge][8]>edges[b.edge][8]?a:b).edge
  }
  const way=edges[selected],limit=+$('road').value
  updated=limit<0||!way?normal:graph.route(from,to,{...config,way:way[2],limit})
  $('name').textContent=way?way[3]+' · OSM '+way[2]:'Abschnitt wählen'
  $('evidence').textContent=way?('Richtung hin / zurück · '+way.slice(5,7).map(v=>v<0?'gesperrt':v||'unbekannt').join(' / ')+' · '+(Object.entries(way[7]).map(([k,v])=>k+' '+v).join(' · ')||'keine Bedingung erfasst')):''
  $('result').textContent=updated?time(updated.seconds)+' · '+km(updated.meters):'Kein Weg im Modell'
  const diff=normal&&updated?Math.round(updated.seconds-normal.seconds):null
  $('impact').textContent=diff===null?'Keine Zeitdifferenz verfügbar':diff===0?'Gleiche Modellfahrzeit':(diff>0?'+':'−')+Math.abs(diff)+' Sekunden'
  const missing=updated?.steps.filter(p=>p.evidence==='assumed'||p.evidence==='unresolved').length
  $('ref').textContent=(normal?'Ohne Eingriff '+time(normal.seconds)+' · '+km(normal.meters):'Keine Ausgangsroute')+(updated?' · '+missing+' Abschnitte mit Näherung oder offener Bedingung':'')
  draw()
}
function preset(){
  if($('route').selectedIndex===4)$('route').selectedIndex=0
  const [x,y,a,b]=pairs[$('route').selectedIndex]
  from=graph.nearest(x,y);to=graph.nearest(a,b)
  selected=undefined;zoom=1;center=[0,-250];compute()
}
function select(m){mode=m;for(const id of ['a','b','edge']) $(id).setAttribute('aria-pressed',String(m===id))}
for(const id of ['a','b','edge']) $(id).onclick=()=>select(id)
canvas.onclick=e=>{
  const x=(e.offsetX-w/2)/scale+center[0],y=(e.offsetY-h/2)/scale+center[1]
  if(mode==='edge'){
    let best=(20/scale)**2
    paths.forEach((path,i)=>{
      for(let j=1;j<path.length;j++){
        const [u,v]=path[j-1],dx=path[j][0]-u,dy=path[j][1]-v
        const t=Math.max(0,Math.min(1,((x-u)*dx+(y-v)*dy)/(dx*dx+dy*dy||1)))
        const d=(x-u-t*dx)**2+(y-v-t*dy)**2
        if(d<best){best=d;selected=i}
      }
    })
  }else{
    if(mode==='a')from=graph.nearest(x,y);else to=graph.nearest(x,y)
    $('route').selectedIndex=4
    select(mode==='a'?'b':'edge')
  }
  compute()
}
$('zoomIn').onclick=()=>{zoom=Math.min(8,zoom*1.6);if(selected!==undefined)center=nodes[edges[selected][0]];draw()}
$('zoomOut').onclick=()=>{zoom=Math.max(1,zoom/1.6);if(zoom===1)center=[0,-250];draw()}
$('fit').onclick=()=>{zoom=1;center=[0,-250];draw()}
$('route').onchange=preset
$('reset').onclick=()=>{$('road').value='0';$('wet').checked=false;$('weekday').checked=true;$('hour').value=12;select('edge');preset()}
for(const id of ['road','wet','weekday','hour'])$(id).oninput=compute
window.addEventListener('resize',draw)
select('edge');preset()
