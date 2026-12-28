'use strict'
// Optional offline test against the two static documents and local Chrome.
const {chromium}=require(process.env.PW_PATH||'playwright')
const {pathToFileURL}=require('node:url')
const path=require('node:path')
const assert=require('node:assert/strict')
;(async()=>{
  const browser=await chromium.launch({channel:'chrome',headless:true,args:['--disable-background-networking']})
  try {
    for(const width of [320,390,1280]){
      const p=await browser.newPage({viewport:{width,height:840},offline:true})
      const errors=[]
      p.on('pageerror',e=>errors.push(String(e)))
      await p.route('**/*',r=>{
        if(r.request().url().startsWith('file:'))return r.continue()
        errors.push(r.request().url())
        return r.abort()
      })
      const fits=async()=>assert(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
      await p.goto(pathToFileURL(path.resolve(__dirname,'index.html')).href)
      await p.click('#regionLink')
      await p.waitForSelector('#road option',{state:'attached'})
      assert.equal(await p.textContent('#city'),'Freiburg')
      assert.equal(await p.textContent('#fallback'),'82,32 s')
      assert.equal(await p.textContent('#strict'),'158,65 s')
      assert.match(await p.textContent('#raw'),/00:00-06:00,22:00-24:00/)
      assert.match(await p.textContent('#evidence'),/Bedingung unbekannt/)
      if(width===1280 && process.argv[2]) await p.screenshot({path:process.argv[2],quality:92})
      await fits()
      await p.click('#zoom')
      const target=await p.evaluate(()=>{
        const [x,y]=position(de.paths[419][0])
        return {x,y}
      })
      await p.locator('#map').click({position:target})
      assert.match(await p.locator('#road option:checked').textContent(),/Helligestraße/)
      await p.click('#zoom')
      await p.selectOption('#pair','1')
      for(const [hour,time] of [['21:59','167,35 s'],['22:00','193,08 s'],['05:59','193,08 s'],['06:00','167,35 s']]){
        await p.selectOption('#hour',hour)
        assert.equal(await p.textContent('#strict'),time)
      }
      await p.selectOption('#pair','2')
      assert.equal(await p.textContent('#strict'),'Kein Weg')
      await p.selectOption('#pair','3')
      await p.selectOption('#hour','07:00')
      assert.equal(await p.textContent('#strict'),'48,86 s')
      await p.uncheck('#weekday')
      assert.equal(await p.textContent('#strict'),'42,88 s')
      await p.click('summary')
      await fits()
      await p.click('#ch')
      assert.equal(await p.isVisible('#routes'),false)
      assert.equal(await p.isVisible('#inventory'),true)
      assert.match(await p.textContent('#date'),/unbekannt/)
      assert.match(await p.textContent('#source'),/switzerland-latest\.osm\.pbf/)
      assert.equal(await p.textContent('#total'),'379')
      for(const [value,n] of [['20',49],['30',144],['50',156],['all',379],['unknown',30]]){
        await p.selectOption('#filter',value)
        assert.equal(await p.locator('#road option').count(),n)
        assert.match(await p.textContent('#evidence'),/Bedingungen unbekannt/)
      }
      await p.selectOption('#road',{index:29})
      assert.match(await p.textContent('#evidence'),/Kein Tempowert/)
      await p.click('#zoom')
      await fits()
      await p.click('#de')
      assert.equal(await p.textContent('#strict'),'42,88 s')
      assert.match(await p.textContent('#date'),/13\.09\.2026/)
      await p.click('header a')
      await p.waitForSelector('#atlas')
      assert.deepEqual(errors,[])
      await p.close()
      console.log(width,'passed both samples, four journeys, time boundaries, zoom, map click, five inventory filters and return')
    }
  } finally {await browser.close()}
})().catch(err=>{console.error(err);process.exitCode=1})
