'use strict'
const {chromium}=require(process.env.PW_PATH||'playwright')
const {pathToFileURL}=require('node:url')
const path=require('node:path')
const assert=require('node:assert/strict')
;(async()=>{
  const browser=await chromium.launch({channel:'chrome',headless:true,
    args:['--disable-background-networking','--disable-sync','--disable-component-update',
      '--host-resolver-rules=MAP * ~NOTFOUND']})
  try{
    for(const width of [320,390,820,1280]){
      const page=await browser.newPage({viewport:{width,height:900},offline:true,
        serviceWorkers:'block',reducedMotion:'reduce'})
      page.setDefaultTimeout(4000)
      const errors=[]
      page.on('pageerror',err=>errors.push(String(err)))
      await page.route('**/*',route=>{
        if(route.request().url().startsWith('file:'))return route.continue()
        errors.push(route.request().url())
        return route.abort()
      })
      const fits=async()=>assert.deepEqual(await page.evaluate(()=>Array.from(
        document.querySelectorAll('body *')).filter(e=>e.getBoundingClientRect().right>innerWidth+0.1)
        .map(e=>[e.tagName,e.id,e.getBoundingClientRect().right]).slice(-5)),[], 'overflow at '+width)
      const read=id=>page.textContent('#'+id)
      const pick=(id,index)=>page.selectOption('#'+id,{index})
      await page.goto(pathToFileURL(path.resolve(__dirname,'journey.html')).href)
      await page.click('[href="departures.html"]')
      await page.waitForSelector('#rows button')
      assert.equal(await read('arrival'),'22:01:09 Uhr')
      assert.match(await read('event'),/50 auf 30/)
      await fits()
      if(width===1280&&process.argv[2])await page.screenshot({path:process.argv[2],quality:90})
      if(width===320&&process.argv[3])await page.screenshot({path:process.argv[3],fullPage:true,quality:90})
      await pick('curve',0)
      assert.equal(await read('arrival'),'21:56:10 Uhr')
      await pick('closure',1)
      assert.equal(await read('arrival'),'21:56:14 Uhr')
      await pick('initial',1)
      assert.equal(await read('arrival'),'21:50:50 Uhr')
      await pick('queue',1)
      assert.equal(await read('arrival'),'21:55:50 Uhr')
      for(const [i,t] of ['21:55:50','22:00:50','22:06:01','22:11:01'].entries()){
        const button=page.locator('#rows button').nth(i)
        await button.click()
        assert.equal(await button.getAttribute('aria-pressed'),'true')
        assert.equal(await read('arrival'),t+' Uhr')
        await fits()
      }
      await pick('queue',2)
      assert.equal(await read('arrival'),'Ankunft offen')
      assert.equal(await page.locator('#rows em:visible').count(),0)
      assert.equal(await read('detail'),'')
      await fits()
      await pick('queue',0)
      assert.equal(await page.locator('#rows em:visible').count(),4)
      assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
      assert.deepEqual(errors,[])
      await page.close()
    }
    console.log('PASS: offline comparison, four widths, all controls, queue abstention and recovery.')
  }finally{await browser.close()}
})().catch(err=>{console.error(err);process.exitCode=1})
