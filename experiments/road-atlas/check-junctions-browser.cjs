'use strict'
// Optional offline smoke test. Use an existing Playwright installation and local Chrome.
const {chromium}=require(process.env.PW_PATH||'playwright')
const {pathToFileURL}=require('node:url')
const path=require('node:path')
const assert=require('node:assert/strict')
const expected=[
  ['194,03 s','26,81 s','26,81 s','131,59 s'],
  ['8,39 s','233,68 s','233,68 s','8,39 s'],
  ['25,75 s','38,59 s','Kein Weg','57,12 s'],
  ['14,36 s','14,89 s','32,98 s','14,36 s']
]
;(async()=>{
  const browser=await chromium.launch({channel:'chrome',headless:true,args:['--disable-background-networking']})
  try {
    for (const width of [320,390,1280]){
      const page=await browser.newPage({viewport:{width,height:840},offline:true})
      const errors=[]
      page.on('pageerror',e=>errors.push(String(e)))
      await page.route('**/*',r=>{
        if (r.request().url().startsWith('file:')) return r.continue()
        errors.push(r.request().url())
        return r.abort()
      })
      await page.goto(pathToFileURL(path.resolve(__dirname,'index.html')).href)
      await page.click('#junctionLink')
      await page.waitForSelector('nav [aria-pressed=true]')
      if (width===1280 && process.argv[2]) await page.screenshot({path:process.argv[2],quality:92})
      for (let i=0;i<4;i++){
        await page.locator('nav button').nth(i).click()
        await page.locator('#details summary').click()
        assert.match(await page.textContent('#evidence'),/OSM-Wege/)
        for (const noReturn of [false,true]) for (const reverse of [false,true]){
          await page.setChecked('#noReturn',noReturn)
          await page.setChecked('#reverse',reverse)
          assert.equal(await page.textContent('#before'),expected[i][reverse?3:0])
          assert.equal(await page.textContent('#after'),expected[i][reverse?3:noReturn?2:1])
          assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
          assert.equal(await page.locator('nav [aria-pressed=true]').count(),1)
        }
        await page.uncheck('#reverse')
        await page.uncheck('#noReturn')
        if (i===3) assert.match(await page.textContent('#why'),/2,2 m/)
        await page.click('#zoom')
        assert.equal(await page.textContent('#zoom'),'Ganze Strecke')
        await page.click('#zoom')
        await page.locator('#details summary').click()
      }
      await page.click('header a')
      await page.waitForSelector('#atlas')
      assert.deepEqual(errors,[])
      await page.close()
      console.log(width,'passed all four cases, both controls, details, zoom and return')
    }
  } finally {await browser.close()}
})().catch(err=>{console.error(err);process.exitCode=1})
