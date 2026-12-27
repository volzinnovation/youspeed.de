'use strict'
const get=id=>document.getElementById(id)
const text=(id,value)=>{get(id).textContent=value}
const decimal=(n,d=2)=>n.toLocaleString('de-DE',{minimumFractionDigits:d,maximumFractionDigits:d})
const pad=n=>String(n).padStart(2,'0')
const hms=n=>[Math.floor(n/3600)%24,Math.floor(n/60)%60,n%60].map(pad).join(':')
const days=['Mo','Di','Mi','Do','Fr','Sa','So']
const names={fixed:'Startweg · Startwerte',same:'Startweg · laufende Uhr',timed:'Neu berechnet · laufende Uhr'}
const sources={time:'Zeitfenster',wet:'Nässe',mapped:'Grundwert',assumed:'Ersatzwert',unresolved:'Bedingung offen'}
const network=timedNetwork(region,makeGraph)
const lines=region.edges.map(e=>[region.nodes[e[0]],...e[9],region.nodes[e[1]]])
let pair,options,runs,selected,stages=[],current=0

function clock(t){
  const n=Math.round((options.start+t)*100)
  const later=Math.floor(n/8640000)
  return (later?days[(options.day+later)%7]+' ':'')+hms(Math.floor(n/100))+','+pad(n%100)
}

// Cut the displayed line in distance order, respecting the direction traveled.
function slice(stage){
  const path=lines[stage.arc.edge].slice()
  if(stage.arc.direction==='backward')path.reverse()
  const lengths=path.slice(1).map(([x,y],i)=>Math.hypot(x-path[i][0],y-path[i][1]))
  const total=lengths.reduce((x,y)=>x+y,0)
  const a=total*stage.before/stage.arc.meters,b=total*(stage.before+stage.meters)/stage.arc.meters
  const points=[]
  let d=0
  lengths.forEach((length,i)=>{
    if(d<b && d+length>a && length){
      for(const f of [Math.max(0,(a-d)/length),Math.min(1,(b-d)/length)]){
        points.push(path[i].map((x,j)=>x+(path[i+1][j]-x)*f))
      }
    }
    d+=length
  })
  return points
}

function draw(){
  const canvas=get('map'),ctx=canvas.getContext('2d')
  const w=canvas.clientWidth,h=canvas.clientHeight,ratio=Math.min(2,window.devicePixelRatio||1)
  canvas.width=w*ratio;canvas.height=h*ratio
  ctx.scale(ratio,ratio)
  const coords=[region.nodes[pair.from],region.nodes[pair.to]]
  if(runs)for(const route of [runs.fixed,runs.timed]){
    for(const step of route.steps)coords.push(...lines[step.arc.edge])
  }
  const [x,y]=[0,1].map(i=>coords.map(p=>p[i]))
  const x0=Math.min(...x),x1=Math.max(...x),y0=Math.min(...y),y1=Math.max(...y)
  const scale=Math.min((w-74)/(x1-x0||1),(h-68)/(y1-y0||1))
  const pt=([x,y])=>[w/2+(x-(x0+x1)/2)*scale,h/2+(y-(y0+y1)/2)*scale]
  ctx.lineJoin=ctx.lineCap='round'
  function stroke(paths,color,width){
    ctx.beginPath()
    for(const p of paths){
      ctx.moveTo(...pt(p[0]))
      for(let i=1;i<p.length;i++)ctx.lineTo(...pt(p[i]))
    }
    ctx.lineWidth=width;ctx.strokeStyle=color;ctx.stroke()
  }
  stroke(lines,'#2c4551',1.6)
  if(runs){
    // Label just the long, distinct streets, keeping the route lines on top.
    const labels=new Set()
    ctx.textAlign='center';ctx.font='600 12px system-ui';ctx.fillStyle='#bad0d7'
    ctx.strokeStyle='#10232d';ctx.lineWidth=4
    for(const {arc} of [...runs.fixed.steps,...runs.timed.steps].sort((a,b)=>b.arc.meters-a.arc.meters)){
      const name=road(arc)
      if(labels.has(name)||name==='Rampe')continue
      const path=lines[arc.edge]
      let [x,y]=pt(path[0]),[u,v]=pt(path.at(-1))
      if(u<x){[x,u]=[u,x];[y,v]=[v,y]}
      if(Math.hypot(u-x,v-y)<ctx.measureText(name).width+26)continue
      ctx.save()
      ctx.translate((x+u)/2,(y+v)/2)
      ctx.rotate(Math.atan2(v-y,u-x))
      ctx.strokeText(name,0,-12);ctx.fillText(name,0,-12)
      ctx.restore()
      labels.add(name)
    }
    stroke(runs.fixed.steps.map(s=>lines[s.arc.edge]),'#ffc776',8)
    stroke(runs.timed.steps.map(s=>lines[s.arc.edge]),'#79ebd3',4)
    const stage=stages[current],path=slice(stage)
    if(path.length){
      stroke([path],'#061318',10)
      stroke([path],'#ffffff',5)
      const [x,y]=pt(path[0])
      ctx.beginPath();ctx.arc(x,y,5,0,Math.PI*2);ctx.fillStyle='#fff';ctx.fill()
    }
  }
  ctx.textAlign='center';ctx.textBaseline='middle';ctx.font='bold 14px system-ui'
  for(const [label,index] of [['S',pair.from],['Z',pair.to]]){
    const [x,y]=pt(region.nodes[index])
    ctx.fillStyle='#eaf3f7';ctx.beginPath();ctx.arc(x,y,12,0,Math.PI*2);ctx.fill()
    ctx.fillStyle='#0c1a21';ctx.fillText(label,x,y)
  }
  canvas.setAttribute('aria-label',pair.name+' · Start S und Ziel Z'+(runs?' · Etappe '+stages[current].label+' in Weiß':' · keine berechnete Verbindung'))
}

const road=arc=>region.edges[arc.edge][3]==='trunk_link'?'Rampe':region.edges[arc.edge][3]
function inspect(index){
  current=index
  const s=stages[index],{arc}=s
  for(const [i,row] of [...get('rows').rows].entries()){
    row.classList.toggle('active',i===index)
    row.querySelector('button').setAttribute('aria-pressed',String(i===index))
  }
  get('prev').disabled=index===0
  get('next').disabled=index===stages.length-1
  text('stageTitle','Etappe '+s.label+' · '+road(arc))
  text('stageText',clock(s.enter)+' – '+clock(s.exit)+' · '+decimal(s.meters)+' m bei '+s.kmh+' km/h · '+sources[s.evidence])
  const dir=arc.direction==='forward'?'vorwärts':'rückwärts'
  const state=s.active===null?'offen':s.active?'aktiv':'inaktiv'
  const evidence=arc.rule.raw?arc.rule.raw+' · '+state:'Keine Bedingung in dieser Richtung'
  text('raw','Abschnitt '+arc.edge+' · OSM '+region.edges[arc.edge][2]+' · '+dir+' · '+evidence)
  draw()
}

function show(kind){
  selected=kind
  for(const button of get('results').children)button.setAttribute('aria-pressed',String(button.id===kind))
  const rows=get('rows')
  rows.replaceChildren()
  stages=[]
  text('heading','Etappen · '+names[kind])
  for(const [i,step] of runs[kind].steps.entries()){
    let before=0
    step.parts.forEach((part,j)=>{
      const label=pad(i+1)+(step.parts.length>1?String.fromCharCode(97+j):'')
      const s={...part,arc:step.arc,label,before}
      before+=part.meters
      const index=stages.length
      stages.push(s)
      const row=rows.insertRow()
      const button=document.createElement('button')
      button.textContent=label
      button.setAttribute('aria-label','Etappe '+label+' zeigen')
      row.insertCell().append(button)
      row.onclick=()=>inspect(index)
      const values=[road(s.arc),clock(s.enter),clock(s.exit),decimal(s.exit-s.enter),decimal(s.meters),s.kmh,sources[s.evidence]]
      for(const v of values){
        const td=row.insertCell()
        td.textContent=v
        td.dataset.label=rows.parentElement.tHead.rows[0].cells[td.cellIndex].textContent
      }
      row.lastElementChild.className=s.active?'event':s.arc.unknown||s.evidence==='assumed'?'alert':''
    })
  }
  const firstChange=stages.findIndex(s=>s.before>0)
  inspect(firstChange<0?0:firstChange)
}

function summary(){
  const {fixed,same,timed}=runs
  const max=Math.max(fixed.seconds,same.seconds,timed.seconds)
  for(const [key,route] of Object.entries(runs)){
    const b=document.createElement('button')
    b.id=key;b.className='run '+key
    const name=document.createElement('span'),time=document.createElement('b'),end=document.createElement('small')
    name.textContent=names[key]
    time.textContent=decimal(route.seconds)+' s'
    end.textContent=decimal(route.meters,1)+' m · Ankunft '+clock(route.seconds)
    const track=document.createElement('span'),bar=document.createElement('span')
    track.className='track';bar.className='bar'
    bar.style.width=route.seconds/max*100+'%'
    track.append(bar)
    b.append(name,time,track,end)
    b.onclick=()=>show(key)
    get('results').append(b)
  }
  const diff=same.seconds-fixed.seconds,gain=same.seconds-timed.seconds
  const change=Math.abs(diff)<1e-7?'Die Fahrzeit auf dem Startweg bleibt gleich.':
    'Die Fahrzeit auf dem Startweg '+(diff>0?'steigt':'sinkt')+' um '+decimal(Math.abs(diff))+' s.'
  text('effect',change+' '+(gain>1e-7?'Mit laufender Uhr ist der neue Weg '+decimal(gain)+' s schneller als der Startweg.':'Eine neue Wegwahl spart hier keine Zeit.'))
  const arcs=[...fixed.steps,...timed.steps].map(s=>s.arc)
  text('warning',arcs.some(a=>a.missing)?'Grundwert fehlt. Die Annahme von 30 km/h kann unter dem Nässewert von 50 km/h liegen. Ein Zeitgewinn wäre ein Effekt der Annahme.':
    arcs.some(a=>a.unknown)?'Gewichtsbedingung ungeklärt. Die Rechnung nutzt den Grundwert. Die Wirkung der Bedingung bleibt unbekannt.':'')
  const split=timed.steps.find(s=>s.parts.length>1)
  const both=split?.parts
  text('explain',split?'Um '+clock(both[1].enter)+' wechselt der Modellwert in Abschnitt '+split.arc.edge+
    ' von '+both[0].kmh+' auf '+both[1].kmh+' km/h. Nur die restlichen '+decimal(both[1].meters)+' m dieses Abschnitts erhalten den neuen Wert.':
    'Auf dem neu berechneten Weg ändert sich kein Wert innerhalb eines Abschnitts.')
}

function update(){
  const t=get('start').valueAsNumber/1000
  const weather=get('weather').value
  options={day:+get('day').value,start:t,wet:['wet','clear'].includes(weather),
    flip:['rain','clear'].includes(weather)?8:null,strict:get('strict').checked}
  const valid=get('start').validity.valid&&Number.isInteger(t)
  const result=valid?network.compare(pair.from,pair.to,options):null
  runs=result?.fixed?result:null
  get('results').replaceChildren()
  get('rows').replaceChildren()
  get('inspect').hidden=get('stages').hidden=!runs
  if(!runs){
    text('effect',valid?'Kein Weg im gefilterten Ausschnitt.':'Bitte eine vollständige Uhrzeit wählen.')
    text('warning',valid?'Richtungen ohne Grundwert oder mit offener Bedingung fehlen. Das ist keine Aussage zur Befahrbarkeit.':'')
    text('explain','')
    draw()
    return
  }
  summary()
  show(selected)
}

function preset(){
  pair=journeyPairs[+get('pair').value]
  get('day').value='0'
  get('start').value=hms(pair.start)
  get('weather').value=pair.flip?'rain':'dry'
  get('strict').checked=false
  selected='timed'
  update()
}
journeyPairs.forEach((p,i)=>get('pair').add(new Option(p.name,i)))
days.forEach((day,i)=>get('day').add(new Option(day,i)))
get('pair').onchange=preset
for(const id of ['start','weather','day','strict'])get(id).oninput=update
get('prev').onclick=()=>inspect(current-1)
get('next').onclick=()=>inspect(current+1)
window.addEventListener('resize',draw)
preset()
