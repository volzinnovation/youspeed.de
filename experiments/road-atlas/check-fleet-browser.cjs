'use strict'
const {chromium}=require(process.env.PW_PATH||'playwright')
const assert=require('node:assert/strict')
const path=require('node:path')
const {pathToFileURL}=require('node:url')

;(async()=>{
  const browser=await chromium.launch({executablePath:process.env.CHROME_PATH||
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',args:['--disable-background-networking']})
  try{
    for(const width of [320,390,820,1280]){
      const page=await browser.newPage({offline:true,serviceWorkers:'block',viewport:{width,height:940}})
      page.setDefaultTimeout(4500)
      const errors=[]
      page.on('pageerror',e=>errors.push(e.message))
      page.on('request',req=>{if(/^https?:/.test(req.url()))errors.push('Unexpected request')})
      await page.goto(pathToFileURL(path.resolve(__dirname,'woladen.html')).href)
      assert.equal(await page.locator('#verdict').innerText(),'Vorne liegt Mitte')
      if(process.argv[2]&&(width===390||width===1280))
        await page.screenshot({path:path.join(process.argv[2],'atlas-'+width+'.png'),fullPage:true})
      const options=page.locator('#options button')
      await page.locator('#scene').selectOption('outage')
      assert.equal(await page.locator('#verdict').innerText(),'Vorne liegt Ost')
      assert.ok(await options.nth(1).isDisabled())
      await page.locator('#closure').check()
      await options.nth(0).focus()
      await page.keyboard.press('Enter')
      assert.match(await page.locator('#route').innerText(),/Über West/)
      for(const scene of ['holiday','outage','disruption','silence']){
        await page.locator('#scene').selectOption(scene)
        for(const age of ['60','600','780','960']){
          await page.locator('#age').selectOption(age)
          assert.equal(await options.count(),3)
          for(const row of await options.all())assert.ok((await row.locator('small').innerText()).length>7)
          assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),width)
          if(age==='960'){
            assert.equal(await page.locator('#verdict').innerText(),'Keine Rangfolge')
            assert.equal(await page.locator('button:disabled').count(),3)
            assert.equal(await page.locator('#bars span').count(),0)
          }
        }
      }
      assert.deepEqual(errors,[])
      await page.close()
      console.log(width,'passed')
    }
  }finally{await browser.close()}
})()
