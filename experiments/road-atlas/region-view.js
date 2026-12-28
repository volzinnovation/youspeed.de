'use strict'
const $=id=>document.getElementById(id)
const canvas=$('map'),ctx=canvas.getContext('2d')
const de=freiburgModel(freiburg,makeGraph),ch=baselInventory(basel)
const colors={20:'#79ebd3',30:'#8bcaff',50:'#ffc776',unknown:'#ff9daf'}
const num=(n,d=0)=>n.toLocaleString('de-DE',{minimumFractionDigits:d,maximumFractionDigits:d})
const transitions=['05:59','06:00','06:59','07:00','12:00','17:59','18:00','21:59','22:00','23:00']
for(const [i,pair] of freiburgPairs.entries()) $('pair').add(new Option(pair[2],i))
for(const key of transitions) $('hour').add(new Option(key,key))
$('hour').value='12:00'
let swiss=false, expanded=false, paths, run, focus, rows, position

function legend(items){
  $('legend').replaceChildren()
  for (const [text,color] of items){
    const span=document.createElement('span')
    span.style.color=color
    span.append(document.createElement('i'),text)
    $('legend').append(span)
  }
}

function render(){
  const data=swiss ? basel : freiburg
  const label=swiss ? 'Basel' : 'Freiburg'
  $('city').textContent=label
  $('de').setAttribute('aria-pressed',String(!swiss))
  $('ch').setAttribute('aria-pressed',String(swiss))
  $('inventory').hidden=!swiss
  $('routes').hidden=swiss
  $('date').textContent=swiss ? 'Basel · Datum der Kartendaten unbekannt' : 'Freiburg · Karte vom 13.09.2026'
  $('source').textContent=data.source.pbf+' · '+data.schema+' · SHA-256 der Quelldatenbank '+data.source.sha256
  paths=swiss ? ch.paths : de.paths
  if(swiss){
    run=null
    const filter=$('filter').value
    rows=ch.rows.filter(row=>filter==='all'||filter===row.category)
    $('total').textContent=ch.rows.length
    $('unknown').textContent=ch.counts.unknown
    $('breakdown').textContent=rows.length+' Wege in der Auswahl'
    $('method').textContent='Der nationale Datensatz enthält keine Tabelle für Fahrtrichtungen. Der Dateiname belegt kein Kartendatum. Die Linien zeigen nur die gespeicherten Werte, keine geprüften Tempolimits.'
    $('network').textContent='Dieser Ausschnitt ist unabhängig von Freiburg. Die Wege werden weder verbunden noch für eine grenzüberschreitende Rechnung verwendet.'
    legend(Object.entries(colors).map(([v,c])=>[(v==='unknown'?'Ohne Wert':v+' km/h')+' · '+ch.counts[v],c]))
  } else {
    const [hour,minute]=$('hour').value.split(':').map(Number)
    run=de.run(+$('pair').value,{hour,minute,weekday:$('weekday').checked,wet:false})
    const {strict,fallback,exceptions,highlights,counts}=run
    for (const [route,id,m] of [[fallback,'fallback','m1'],[strict,'strict','m2']]){
      $(id).textContent=route?num(route.seconds,2)+' s':'Kein Weg'
      $(m).textContent=route?num(route.meters,1)+' m':'im Ausschnitt'
    }
    const diff=strict&&fallback ? strict.seconds-fallback.seconds : null
    $('change').textContent=diff===null ? 'Ohne Ersatzwerte fehlt eine Verbindung.' :
      diff<1e-7 ? 'Beide Rechnungen ergeben dieselbe Zeit.' : 'Ohne Ersatzwerte dauert die Fahrt '+num(diff,2)+' s länger.'
    $('summary').textContent=fallback ? 'Strecke mit Ersatzwerten · '+exceptions.unknown+' von '+fallback.steps.length+
      ' Abschnitten mit offener Bedingung, '+exceptions.missing+' ohne Tempowert.' : 'Die Endpunkte sind im Modell nicht verbunden.'
    $('method').textContent='Wir halten die Abfahrtszeit fest. Die orange Strecke nutzt bei offener Bedingung den Basiswert und bei fehlendem Wert 30 km/h oder 7 km/h im verkehrsberuhigten Bereich. Die grüne Strecke lässt solche Richtungen aus. Ampeln, Abbiegeverbote und Zufahrt sind ungeprüft.'
    $('network').textContent=num(freiburg.wayCount)+' OSM-Wege · '+num(paths.length)+' Abschnitte · '+
      num(counts.value+counts.unknown+counts.missing)+' Richtungen im Modell. Davon haben '+counts.unknown+
      ' eine offene Bedingung und '+counts.missing+' einen fehlenden Tempowert.'
    const order=new Set([...highlights,...(fallback?.steps.map(s=>s.edge)||[]),
      ...(strict?.steps.map(s=>s.edge)||[]),...paths.keys()])
    rows=[...order].map(index=>({...run.sections[index],index}))
    legend([['Mit Ersatzwerten','#ffc776'],['Ohne Ersatzwerte','#79ebd3'],['Prüfung','#fff']])
  }
  $('road').replaceChildren(...rows.map(s=>new Option(s.name+' · OSM '+s.way+(swiss?'':' · Abschnitt '+s.index),s.index)))
  inspect()
}

function inspect(){
  focus=Number($('road').value)
  const info=$('evidence')
  info.replaceChildren()
  $('raw').textContent=''
  function explain(text,flag=false){
    const p=document.createElement('p')
    p.textContent=text
    if(flag)p.className='unknown'
    info.append(p)
  }
  if(swiss){
    const row=ch.rows[focus]
    explain(row.raw===null?'Kein Tempowert überliefert.':'Kartenwert '+row.raw+' km/h',row.raw===null)
    explain('Fahrtrichtung und Bedingungen unbekannt.')
    $('raw').textContent='maxspeed = '+(row.raw??'—')
  }else{
    const s=run.sections[focus]
    for(const [name,d] of [['Vorwärts',s.forward],['Rückwärts',s.backward]]){
      const label=de.quality(d)
      let text
      if(label==='blocked')text='keine Freigabe im Modell'
      else if(label==='unknown')text='Bedingung unbekannt · Ersatz '+d.fallbackKmh+' km/h'
      else if(label==='missing')text='Wert fehlt · Annahme '+d.fallbackKmh+' km/h'
      else text=d.kmh+' km/h'+(d.rule.raw ? (d.rule.active?' · Zeitfenster aktiv':' · Zeitfenster inaktiv'):'')
      explain(name+' · '+text,label==='unknown'||label==='missing')
    }
    $('raw').textContent=Object.entries(s.tags).map(([k,v])=>k+' = '+v).join(' · ')
  }
  draw()
}

function draw(){
  const w=canvas.clientWidth,h=canvas.clientHeight,ratio=Math.min(2,devicePixelRatio||1)
  canvas.width=w*ratio;canvas.height=h*ratio
  ctx.scale(ratio,ratio)
  const bounds=[]
  if(expanded)bounds.push(...paths.flat())
  else {
    for(const route of [run?.fallback,run?.strict]) for(const s of route?.steps||[]) bounds.push(...paths[s.edge])
    bounds.push(...paths[focus])
  }
  const x=bounds.map(p=>p[0]),y=bounds.map(p=>p[1])
  const l=Math.min(...x),r=Math.max(...x),t=Math.min(...y),b=Math.max(...y)
  const minSpan=swiss?280:180
  const scale=Math.min((w-55)/Math.max(minSpan,r-l),(h-110)/Math.max(minSpan,b-t))
  position=([x,y])=>[w/2+(x-(l+r)/2)*scale,h/2+12+(y-(t+b)/2)*scale]
  ctx.lineCap=ctx.lineJoin='round'
  function lines(indices,color,width){
    ctx.beginPath()
    for(const i of indices){
      const path=paths[i]
      ctx.moveTo(...position(path[0]))
      for(const pt of path.slice(1))ctx.lineTo(...position(pt))
    }
    ctx.lineWidth=width;ctx.strokeStyle=color;ctx.stroke()
  }
  lines(paths.keys(),'#354e59',1.8)
  if(swiss){
    for(const [v,color] of Object.entries(colors))
      lines(rows.filter(row=>row.category===v).map(row=>row.index),color,2.4)
  }else{
    if(run.fallback)lines(run.fallback.steps.map(s=>s.edge),'#ffc776',8)
    if(run.strict)lines(run.strict.steps.map(s=>s.edge),'#79ebd3',4)
  }
  lines([focus],'#112029',7)
  lines([focus],'white',3)
  ctx.font='bold 14px system-ui';ctx.textAlign='center';ctx.textBaseline='middle'
  if(run)for(const [name,index] of [['A',run.from],['B',run.to]]){
    const [cx,cy]=position(freiburg.nodes[index])
    ctx.fillStyle='#eff8f8';ctx.beginPath();ctx.arc(cx,cy,13,0,Math.PI*2);ctx.fill()
    ctx.fillStyle='#10232d';ctx.fillText(name,cx,cy)
  }
  const meters=[500,200,100,50,20,10,5,2,1].find(m=>m*scale<w*.23)||1
  ctx.textAlign='left';ctx.fillStyle='#f0f8ff';ctx.fillRect(15,h-14,meters*scale,2)
  ctx.fillText(meters+' m',15,h-26)
  $('zoom').textContent=expanded?(swiss?'Auswahl vergrößern':'Strecke vergrößern'):'Gesamter Ausschnitt'
  canvas.setAttribute('aria-label',$('city').textContent+' · '+$('road').selectedOptions[0].text)
}

canvas.onclick=event=>{
  let best=16**2, picked
  for (const row of rows){
    const points=paths[row.index].map(position)
    for (let k=1;k<points.length;k++){
      const [a,b]=points[k-1], [c,d]=points[k], u=c-a, v=d-b
      const x=event.offsetX-a, y=event.offsetY-b
      const t=Math.max(0,Math.min(1,(x*u+y*v)/(u*u+v*v||1)))
      const squared=(x-u*t)**2+(y-v*t)**2
      if(squared<best){best=squared;picked=row.index}
    }
  }
  if(picked!==undefined){$('road').value=picked;inspect()}
}
for(const id of ['de','ch'])$(id).onclick=()=>{swiss=id==='ch';expanded=swiss;render()}
$('zoom').onclick=()=>{expanded=!expanded;draw()}
$('road').onchange=inspect
for(const id of ['weekday','hour','pair','filter'])$(id).onchange=render
render()
new ResizeObserver(draw).observe(canvas)
