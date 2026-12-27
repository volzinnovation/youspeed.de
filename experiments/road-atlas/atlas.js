const $=id=>document.getElementById(id)
const graph=makeGraph(region), {edges,nodes}=region
const canvas=$('atlas'),ctx=canvas.getContext('2d')
const paths=edges.map(e=>[nodes[e[0]],...e[9],nodes[e[1]]])
const pairs=[[-3800,-1100,3500,100],[-2400,-1800,2400,-1000],[-1000,2920,-1000,-2200],[-2700,-790,2380,-1450]]
let settings,focus,mapEdge,from,to,selected,mode='edge',normal,updated,zoom=1,center=[0,-250],scale,w,h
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
  if(focus!==undefined){
    stroke([focus],'#112029',5)
    stroke([focus],'#ffffff',2.2)
    const coords=paths[focus],i=Math.floor(coords.length/2)
    const [x,y]=point(coords[i-1]),[u,v]=point(coords[i])
    ctx.save()
    ctx.translate((x+u)/2,(y+v)/2)
    ctx.rotate(Math.atan2(v-y,u-x))
    ctx.beginPath();ctx.moveTo(9,0);ctx.lineTo(-7,-6);ctx.lineTo(-7,6);ctx.closePath()
    ctx.fillStyle='#fff';ctx.fill();ctx.lineWidth=1.5;ctx.strokeStyle='#112029';ctx.stroke()
    ctx.restore()
  }
  if(chargingResult)drawSites()
  for(const [name,index] of [['A',from],['B',to]]){
    const [x,y]=point(nodes[index])
    ctx.fillStyle='#f9fff9';ctx.beginPath();ctx.arc(x,y,12,0,Math.PI*2);ctx.fill()
    ctx.textAlign='center';ctx.fillStyle='#132630';ctx.font='bold 14px system-ui';ctx.fillText(name,x,y+5)
  }
}
const time=s=>Math.floor(Math.round(s)/60)+':'+String(Math.round(s)%60).padStart(2,'0')+' min'
const km=m=>(m/1000).toLocaleString('de-DE',{minimumFractionDigits:2,maximumFractionDigits:2})+' km'
function compute(){
  const config={minute:+$('minute').value,hour:+$('hour').value,wet:$('wet').checked,weekday:$('weekday').checked}
  $('clock').textContent=String(config.hour).padStart(2,'0')+':'+String(config.minute).padStart(2,'0')
  normal=graph.route(from,to,config)
  if(selected===undefined&&normal?.steps.length){
    selected=normal.steps.reduce((a,b)=>edges[a.edge][8]>edges[b.edge][8]?a:b).edge
  }
  const way=edges[selected],limit=+$('road').value
  settings=limit<0||!way?config:{...config,way:way[2],limit}
  updated=settings===config?normal:graph.route(from,to,settings)
  $('name').textContent=way?way[3]+' · OSM '+way[2]:'Abschnitt wählen'
  $('evidence').textContent=way&&limit>=0?'Eingriff gilt für den gesamten OSM-Weg. Prüfung und Eingriff sind getrennt.':''
  $('result').textContent=updated?time(updated.seconds)+' · '+km(updated.meters):'Kein Weg im Modell'
  const diff=normal&&updated?Math.round(updated.seconds-normal.seconds):null
  $('impact').textContent=diff===null?'Keine Zeitdifferenz verfügbar':diff===0?'Gleiche Modellfahrzeit':(diff>0?'+':'−')+Math.abs(diff)+' Sekunden'
  const missing=updated?.steps.filter(p=>{
    const info=graph.inspect(p.edge,settings)
    const evidence=(p.from===info.from?info.forward:info.backward).sourceEvidence
    return evidence==='assumed'||evidence==='unresolved'
  }).length
  $('ref').textContent=(normal?'Ohne Eingriff '+time(normal.seconds)+' · '+km(normal.meters):'Keine Ausgangsroute')+(updated?' · '+missing+' Abschnitte mit Näherung oder offener Bedingung':'')
  refreshCharging(config)
  refreshInspector()
}
function preset(){
  if($('route').selectedIndex===4)$('route').selectedIndex=0
  const [x,y,a,b]=pairs[$('route').selectedIndex]
  from=graph.nearest(x,y);to=graph.nearest(a,b)
  $('inspectSource').value='target';mapEdge=undefined
  selected=undefined;zoom=1;center=[0,-250];compute()
}
function select(m){mode=m;for(const id of ['a','b','edge','inspectMap']) $(id).setAttribute('aria-pressed',String(m===id))}
for(const id of ['a','b','edge','inspectMap']) $(id).onclick=()=>select(id)
canvas.onclick=e=>{
  const x=(e.offsetX-w/2)/scale+center[0],y=(e.offsetY-h/2)/scale+center[1]
  if(mode==='edge'||mode==='inspectMap'){
    let picked
    let best=(20/scale)**2
    paths.forEach((path,i)=>{
      for(let j=1;j<path.length;j++){
        const [u,v]=path[j-1],dx=path[j][0]-u,dy=path[j][1]-v
        const t=Math.max(0,Math.min(1,((x-u)*dx+(y-v)*dy)/(dx*dx+dy*dy||1)))
        const d=(x-u-t*dx)**2+(y-v-t*dy)**2
        if(d<best){best=d;picked=i}
      }
    })
    if(picked===undefined)return
    if(mode==='inspectMap'){
      mapEdge=picked
      $('inspectSource').value='map'
      refreshInspector()
      return
    }
    selected=picked
    $('inspectSource').value='target'
  }else{
    if(mode==='a')from=graph.nearest(x,y);else to=graph.nearest(x,y)
    $('route').selectedIndex=4
    select(mode==='a'?'b':'edge')
  }
  compute()
}
$('zoomIn').onclick=()=>{zoom=Math.min(8,zoom*1.6);if(focus!==undefined)center=midpoint(focus);draw()}
$('zoomOut').onclick=()=>{zoom=Math.max(1,zoom/1.6);if(zoom===1)center=[0,-250];draw()}
$('fit').onclick=()=>{zoom=1;center=[0,-250];draw()}
$('route').onchange=preset
$('reset').onclick=()=>{$('road').value='0';$('wet').checked=false;$('weekday').checked=true;$('hour').value=12;$('minute').value=0;select('edge');preset()}
for(const id of ['road','wet','weekday','hour','minute'])$(id).oninput=compute
window.addEventListener('resize',draw)

// Independently inspect a map selection, the intervention, or an ordered route leg.
const examples=[]
for(const [i,e] of edges.entries()){
  const tags=e[7]
  if(!Object.keys(tags).length)continue
  const label=tags['maxspeed:forward:conditional']?'Nur vorwärts':
    tags['maxspeed:backward:conditional']?'Nur rückwärts':
    tags['maxspeed:conditional']?.includes('wet')?'Nässe':
    tags['maxspeed:conditional']?.includes('hgv')?'Offene Bedingung':'Zeitfenster'
  examples.push({edge:i,label,priority:label.startsWith('Nur')?0:1})
}
examples.sort((a,b)=>a.priority-b.priority)
for(let i=0;i<60;i++)$('minute').add(new Option(String(i).padStart(2,'0'),i))
const hhmm=m=>[Math.floor(m/60),m%60].map(n=>String(n).padStart(2,'0')).join(':')
const speedLabel=n=>n===null?'gesperrt':n+' km/h'
function midpoint(index){
  const coords=paths[index],i=Math.floor(coords.length/2)
  return coords[i].map((v,j)=>(v+coords[i-1][j])/2)
}
function describe(target,type,value,css=''){
  const element=document.createElement(type)
  element.textContent=value
  if(css)element.className=css
  target.append(element)
}
function drawWindow(section,rule){
  const strip=document.createElement('canvas')
  strip.className='window'
  strip.width=1440;strip.height=12
  strip.setAttribute('aria-hidden','true')
  const c=strip.getContext('2d')
  c.fillStyle='#455a64'
  c.fillRect(0,0,1440,12)
  c.fillStyle=rule.weekdayOnly&&!settings.weekday?'#687680':'#79ebd3'
  if(rule.overnight){
    c.fillRect(0,0,rule.endMinute,12)
    c.fillRect(rule.startMinute,0,1440-rule.startMinute,12)
  }else c.fillRect(rule.startMinute,0,rule.endMinute-rule.startMinute,12)
  const x=settings.hour*60+settings.minute
  c.fillStyle='#0c1a21';c.fillRect(x-12,0,24,12)
  c.fillStyle='#fff';c.fillRect(x-6,0,12,12)
  const labels=document.createElement('div')
  labels.className='track'
  for(const name of ['00','06','12','18','24'])describe(labels,'span',name)
  section.append(strip,labels)
}
function explainDirection(item,index,travel){
  const section=document.createElement('article')
  $('directionInfo').append(section)
  const {rule}=item
  const title=(index?'Rückwärts':'Vorwärts')+(travel===item.direction?' · Fahrt':'')
  if(!item.allowed){
    describe(section,'strong',title+' · Keine Freigabe im Netz')
    return
  }
  describe(section,'strong',title+' · '+speedLabel(item.beforeKmh)+
    (item.interventionKmh!==null?' → '+speedLabel(item.kmh):''))
  describe(section,'p',(item.assumed?'Annahme bei fehlendem Wert':'Kartenwert')+' '+speedLabel(item.fallbackKmh))
  if(rule.kind==='none')describe(section,'p','Keine Bedingung für diese Richtung.')
  else if(rule.kind==='unresolved')describe(section,'p','Offen · '+rule.raw+' · Rückfall auf Basiswert','warning')
  else {
    const when=rule.kind==='wet'?'bei Nässe':
      (rule.weekdayOnly?'Mo–Fr ':'')+hhmm(rule.startMinute)+' bis vor '+hhmm(rule.endMinute)+(rule.overnight?' am Folgetag':'')
    describe(section,'p',speedLabel(rule.kmh)+' · '+when+' · '+(rule.active?'aktiv':'inaktiv'))
    if(rule.kind==='time')drawWindow(section,rule)
  }
}
function inspectFocus(recenter=false){
  const source=$('inspectSource').value
  const route=source==='baseline'?normal:source==='scenario'?updated:null
  const pos=$('step').selectedIndex
  const step=route?.steps[pos]
  focus=source==='target'?selected:source==='map'?mapEdge:source==='example'?examples[pos]?.edge:step?.edge
  $('prev').disabled=pos<=0
  $('next').disabled=pos<0||pos+1>=$('step').length
  const info=$('directionInfo')
  const tag=$('focusTag')
  tag.hidden=focus===undefined
  tag.replaceChildren()
  info.replaceChildren()
  $('raw').hidden=focus===undefined
  if(focus===undefined){
    info.textContent=route?'Start und Ziel sind identisch.':'Kein Abschnitt verfügbar.'
    draw()
    return
  }
  const section=graph.inspect(focus,settings)
  const compact=r=>r.allowed?speedLabel(r.beforeKmh)+(r.sourceEvidence==='unresolved'?' · offen':r.sourceEvidence==='assumed'?' · Annahme':''):'gesperrt'
  describe(tag,'strong',section.name+' · OSM '+section.way+' ↗')
  describe(tag,'small','Vorwärts '+compact(section.forward)+' · Rückwärts '+compact(section.backward))
  describe(tag,'small','Ohne Eingriff · '+$('clock').textContent+' Uhr')
  const travel=step?(step.from===section.from?'forward':'backward'):null
  describe(info,'p',section.name+' · '+section.meters.toLocaleString('de-DE')+' m · OSM '+section.way)
  if(step)describe(info,'p','Fahrt '+(pos+1)+' / '+route.steps.length+' · '+speedLabel(step.kmh)+' · '+(section.meters*3.6/step.kmh).toLocaleString('de-DE',{maximumFractionDigits:2})+' s')
  if(section.forward.interventionKmh!==null)describe(info,'p','Ausgangswert → Szenario')
  explainDirection(section.forward,0,travel)
  explainDirection(section.backward,1,travel)
  const raw=$('tags')
  raw.replaceChildren()
  describe(raw,'p','Abschnitt '+focus+' · Knoten '+section.from+' → '+section.to+' · '+section.road)
  for(const [key,value] of Object.entries(section.tags))describe(raw,'p',key+' = '+value)
  if(!Object.keys(section.tags).length)describe(raw,'p','Keine Bedingung im Auszug.')
  if(recenter||zoom>1)center=midpoint(focus)
  if(recenter)zoom=Math.max(2.5,zoom)
  draw()
}
function refreshInspector(reset=false){
  const source=$('inspectSource').value
  const picker=$('step')
  const rows=source==='baseline'?normal?.steps:source==='scenario'?updated?.steps:source==='example'?examples:null
  const previous=reset?0:Math.max(picker.selectedIndex,0)
  picker.replaceChildren()
  $('stepNav').hidden=!rows?.length
  rows?.forEach((item,i)=>{
    const prefix=item.label||String(i+1)
    const e=edges[item.edge]
    picker.add(new Option(prefix+' · '+e[3]+' · '+e[2],item.edge))
  })
  picker.selectedIndex=Math.min(previous,picker.length-1)
  inspectFocus(reset)
}
$('inspectSource').onchange=()=>refreshInspector(true)
$('jumpMap').onclick=()=>$('scene').scrollIntoView()
$('focusTag').onclick=()=>{$('raw').open=true;$('inspect').scrollIntoView({block:'center'})}
$('step').onchange=()=>inspectFocus(true)
for(const [id,delta] of [['prev',-1],['next',1]]){
  $(id).onclick=()=>{$('step').selectedIndex+=delta;inspectFocus(true)}
}
function saveAs(blob,name){
  if(!blob)return
  const anchor=document.createElement('a')
  anchor.href=URL.createObjectURL(blob)
  anchor.download=name
  anchor.click()
  setTimeout(()=>URL.revokeObjectURL(anchor.href),1000)
}
$('saveTrace').onclick=()=>{
  const trace=roadTrace(region,graph,{from,to,normal,updated,settings,focus})
  saveAs(new Blob([JSON.stringify(trace)],{type:'application/geo+json'}),'karlsruhe-verlauf.geojson')
}
$('saveMap').onclick=()=>{
  const image=document.createElement('canvas')
  const ratio=canvas.width/w
  const sources=Object.values(chargingSites.sources).map(source=>source.publisher)
  const band=chargingResult?189:114
  image.width=Math.max(canvas.width,680*ratio)
  image.height=canvas.height+band*ratio
  const c=image.getContext('2d')
  c.fillStyle='#0c1a21';c.fillRect(0,0,image.width,image.height)
  c.drawImage(canvas,(image.width-canvas.width)/2,0)
  c.scale(ratio,ratio)
  c.font='14px system-ui'
  const context=$('clock').textContent+' · '+(settings.weekday?'Mo–Fr':'Sa/So')+' · '+(settings.wet?'nass':'trocken')
  const intervention=settings.way?'OSM '+settings.way+' '+speedLabel(settings.limit||null):'Kein Eingriff'
  const captions=[
    'Karlsruhe · '+context+' · '+intervention,
    'Orange = Ausgangsroute · Grün = Szenario · Rot = Eingriff · Weiß = Prüfung',
    'Prüfung '+(focus===undefined?'–':'OSM '+edges[focus][2]+' · Abschnitt '+focus)+' · Simulation, keine Navigation',
    '© OpenStreetMap-Mitwirkende · ODbL 1.0 · openstreetmap.org/copyright · 13.09.2026'
  ]
  if(chargingResult)captions.push(
    $('chargeKey').textContent+' · '+$('power').selectedOptions[0].text+' · ohne Zufahrt und Ladezeit',
    'Ladestandorte · 20.10.2026 · Mobilithek · '+sources.slice(0,3).join(' · '),
    sources.slice(3).join(' · '))
  c.fillStyle='#e5ebe8'
  captions.forEach((v,i)=>c.fillText(v,15,h+22+25*i,image.width/ratio-30))
  image.toBlob(blob=>saveAs(blob,'karlsruhe-karte.png'))
}

// The station layer reads the road model without changing route selection.
const marks={
  within:['●','Im Zeitrahmen','#e2bbff'],
  over:['●','Länger','#8eaab7'],
  unreachable:['×','Unerreichbar','#ff857c'],
  ambiguous:['○','Mehrdeutig','#edbc7e'],
  far:['×','Über 75 m','#92a2a7']
}
let associations,chargingResult
function chosenSite(){
  return chargingResult?.rows.find(row=>row.site.id===+$('record').value)
}
function drawSites(){
  ctx.save()
  const tiny=w<600
  for(const status of Object.keys(marks).reverse()){
    const color=marks[status][2]
    for(const row of chargingResult.rows){
      if(row.status!==status)continue
      const [x,y]=point([row.site.x,row.site.y])
      const r=(tiny?2:3)+(status==='within'?1.5:0)
      ctx.strokeStyle=color
      ctx.lineWidth=status==='unreachable'?2.4:1.2
      ctx.beginPath()
      if(status==='far'||status==='unreachable'){
        ctx.moveTo(x-r,y-r);ctx.lineTo(x+r,y+r)
        ctx.moveTo(x+r,y-r);ctx.lineTo(x-r,y+r)
      }else{
        ctx.arc(x,y,r,0,Math.PI*2)
        if(status!=='ambiguous'){
          ctx.fillStyle=color;ctx.fill()
          ctx.strokeStyle='#112029'
        }
      }
      ctx.stroke()
    }
  }
  const picked=chosenSite()?.site
  if(picked){
    const [x,y]=point([picked.x,picked.y])
    ctx.lineWidth=2;ctx.strokeStyle='#fff'
    ctx.beginPath();ctx.arc(x,y,9,0,Math.PI*2);ctx.stroke()
    if(picked.status==='unique'){
      ctx.beginPath();ctx.moveTo(x,y);ctx.lineTo(...point(picked.first.foot));ctx.stroke()
    }
  }
  ctx.restore()
}
const extraLabel=row=>Number.isFinite(row.extra)?'+'+Math.round(row.extra)+' s':marks[row.status][1]
function explainSite(){
  const item=chosenSite()
  $('locate').disabled=!item
  const info=$('siteInfo')
  if(!item){info.textContent='Kein Standort im Filter.';return}
  const {site,old}=item
  const road=r=>edges[r.edge][3]+' (OSM '+r.way+', '+r.meters.toLocaleString('de-DE',{maximumFractionDigits:1})+' m)'
  const match=site.status==='far'?'Kein geeigneter Weg im Radius':
    site.status==='ambiguous'?road(site.first)+' oder '+road(site.second):
    road(site.first)+' · Umweg '+extraLabel(old)+' → '+extraLabel(item)
  const sources=[...new Set([site.origin,...site.providers])].map(key=>chargingSites.sources[key].publisher)
  info.textContent=match+' · '+(site.kw?site.kw+' kW':'Keine Anbieterleistung')+' · '+sources.join(', ')
}
function refreshCharging(config){
  const show=$('charging').checked
  $('chargePanel').hidden=$('chargeKey').hidden=$('chargeCredit').hidden=!show
  if(!show){chargingResult=undefined;return}
  if(!associations){
    associations=associateSites(region,chargingSites.sites)
    for(const source of Object.values(chargingSites.sources))
      describe($('publishers'),'p',source.publisher+' · '+source.source)
  }
  const budget=+$('budget').value
  chargingResult=compareSites(graph,associations,from,to,config,settings,+$('power').value,budget)
  const {before,after,rows,gained,lost,fixed}=chargingResult
  $('recordCount').textContent=rows.length+' Standorte'
  $('chargeCounts').replaceChildren()
  for(const [key,[symbol,label,color]] of Object.entries(marks)){
    const row=$('chargeCounts').insertRow()
    const cell=row.insertCell()
    describe(cell,'span',symbol)
    cell.firstChild.style.color=color
    cell.append(' '+label)
    row.insertCell().textContent=before.counts[key]
    row.insertCell().textContent=after.counts[key]
  }
  $('chargeKey').textContent='● ≤ '+budget/60+' min Umweg · '+before.counts.within+' → '+after.counts.within+' Standorte'
  $('changes').textContent=gained+' neu im Zeitrahmen · '+lost+(lost===1?' fällt':' fallen')+' heraus. Umweg je Fahrt berechnet.'
  $('fixedWindow').textContent=fixed?
    'Bei gleicher Gesamtzeit von höchstens '+time(fixed.ceiling)+' bleiben '+before.counts.within+' → '+fixed.within+' Standorte im Zeitrahmen.':
    'Ohne Ausgangsroute fehlt eine gemeinsame Zeitgrenze.'
  const picker=$('record'),previous=picker.value
  picker.replaceChildren()
  const order=Object.keys(marks)
  for(const row of [...rows].sort((a,b)=>order.indexOf(a.status)-order.indexOf(b.status)||a.extra-b.extra)){
    const site=row.site
    const name=site.first&&site.status==='unique'?' · '+edges[site.first.edge][3]:''
    picker.add(new Option('#'+site.id+' · '+extraLabel(row)+name,site.id))
  }
  if(rows.some(row=>String(row.site.id)===previous))picker.value=previous
  explainSite()
}
$('record').onchange=()=>{explainSite();draw()}
$('locate').onclick=()=>{
  const {site}=chosenSite()
  center=[site.x,site.y];zoom=8;draw()
  if(window.innerWidth<=820)$('scene').scrollIntoView()
}
for(const id of ['charging','power','budget'])$(id).onchange=compute
select('edge');preset()
