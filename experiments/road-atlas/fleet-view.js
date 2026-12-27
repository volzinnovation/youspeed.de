'use strict'
;(()=>{
  const byId=id=>document.getElementById(id)
  const plan=fleetRoutes.study(region)
  const reasons={
    selected:'Früheste Ankunft, auch mit Zuschlag',later:'Selbst im besten Fall später',
    outage:'Ausfall gemeldet',congestion:'Belegt',insufficient:'Zu wenige Meldungen',
    'no-ranking':'Vergleich bleibt offen',too_few_free:'Weniger als zwei freie Stationen',
    missing_evidence:'Die Meldelücke verhindert eine Rangfolge.',
    'stale-at-dock':'Meldung bei Ankunft zu alt','stale-at-start':'Daten beim Start zu alt',
    'too-few-routes':'Zu wenige vergleichbare Strecken',overlap:'Zeitfenster überlappen sich',
    'unsupported-route':'Keine belegte Weiterfahrt','no-inbound':'Keine belegte Anfahrt'
  }
  const time=s=>new Date(Math.round(s)*1000).toISOString().slice(11,19)
  const span=r=>time(r.min)+(r.max===r.min?'':' – '+time(r.max))
  const seconds=s=>Math.round(s)+' s'
  const canvas=byId('roads'),ctx=canvas.getContext('2d')
  let current
  function map(){
    const w=canvas.clientWidth,h=canvas.clientHeight,ratio=Math.min(2,window.devicePixelRatio||1)
    canvas.width=w*ratio
    canvas.height=h*ratio
    ctx.scale(ratio,ratio)
    const scale=Math.min((w-42)/1945,(h-50)/810)
    const point=([x,y])=>[w/2+(x+2830)*scale,h/2+(y+1420)*scale]
    function path(i){
      const [a,b,,,,,,,,mid]=region.edges[i]
      ctx.moveTo(...point(region.nodes[a]))
      for(const xy of mid)ctx.lineTo(...point(xy))
      ctx.lineTo(...point(region.nodes[b]))
    }
    function draw(indices,color,width){
      ctx.beginPath()
      for(const i of indices)path(i)
      ctx.lineWidth=width
      ctx.strokeStyle=color
      ctx.stroke()
    }
    ctx.lineJoin=ctx.lineCap='round'
    draw(region.edges.keys(),'#294653',1.2)
    if(!current){
      canvas.setAttribute('aria-label','Ausschnitt ohne gültige Route')
      return
    }
    const {fast,connector,stop}=current
    draw(fast.inbound.sections,'#80f0cd',4)
    draw(fast.outbound.sections,'#92bdff',4)
    function mark(x,y,title,color){
      ctx.beginPath()
      ctx.fillStyle=color
      ctx.arc(x,y,5,0,Math.PI*2)
      ctx.fill()
      ctx.font='bold 14px system-ui'
      ctx.textAlign='center'
      ctx.lineWidth=4
      ctx.strokeStyle='#122831'
      ctx.strokeText(title,x,y-10)
      ctx.fillText(title,x,y-10)
    }
    const [x,y]=point(region.nodes[connector.node])
    ctx.strokeStyle='#ffce85'
    ctx.lineWidth=3
    ctx.setLineDash([3,5])
    ctx.beginPath()
    ctx.moveTo(x,y)
    ctx.lineTo(x,y-80*scale)
    ctx.stroke()
    ctx.setLineDash([])
    mark(...point(region.nodes[2644]),'Start','#80f0cd')
    mark(...point(region.nodes[6256]),'Ziel','#92bdff')
    mark(x,y-80*scale,stop,'#ffce85')
    canvas.setAttribute('aria-label','Strecke über '+stop+' mit erfundener Zufahrt. Dauer unter der Karte.')
  }
  function inspect(row){
    current=row
    for(const button of byId('options').children)
      button.setAttribute('aria-pressed',String(button.value===row?.stop))
    byId('bars').replaceChildren()
    byId('durations').replaceChildren()
    map()
    if(!row){
      byId('route').textContent='Kein Weg mit ausreichend aktuellen Angaben.'
      return
    }
    const {fast,connector}=row
    const meters=fast.inbound.meters+fast.outbound.meters+2*connector.eachWayMeters
    const km=(meters/1000).toLocaleString('de-DE',{maximumFractionDigits:2})
    byId('route').textContent='Über '+row.stop+' · '+km+' km · '+connector.powerKW+' kW · Ankunft '+span(row)+' Uhr'
    const times=[['in','Hinfahrt',fast.inbound.seconds],['stop','Stopp',fast.resume-fast.inbound.seconds],
      ['out','Weiterfahrt',fast.outbound.seconds]]
    for(const [color,label,duration] of times){
      const bar=document.createElement('span'),text=document.createElement('span')
      bar.style.flexGrow=duration
      text.textContent=label+' '+seconds(duration)
      text.className=color
      byId('bars').append(bar)
      byId('durations').append(text,'  ')
    }
    if(row.slow.wait>fast.wait)byId('durations').append(' · Zuschlag bis '+seconds(row.slow.wait-fast.wait))
  }
  function update(){
    const result=plan(fleetSamples[byId('scene').value],Number(byId('age').value),byId('closure').checked)
    byId('verdict').textContent=result.selected?'Vorne liegt '+result.selected:'Keine Rangfolge'
    byId('basis').textContent='Start '+time(result.age)+' Uhr · '+(reasons[result.reason]||'Eine Route zur Ansicht wählen.')
    const list=byId('options')
    list.replaceChildren()
    for(const row of result.alternatives){
      const button=document.createElement('button')
      button.value=row.stop
      button.disabled=!row.fast
      const title=document.createElement('strong'),when=document.createElement('b'),why=document.createElement('small')
      title.textContent=row.stop
      when.textContent=row.fast?span(row):'—'
      why.textContent=reasons[row.reason]+(row.coverage===undefined?'':' · '+Math.round(row.coverage*100)+' % erfasst')
      button.append(title,when,why)
      button.onclick=()=>inspect(row)
      list.append(button)
    }
    inspect(result.alternatives.find(r=>r.stop===result.selected)||result.alternatives.find(r=>r.fast))
  }
  for(const name of ['age','closure','scene'])byId(name).onchange=update
  window.addEventListener('resize',map)
  update()
})()
