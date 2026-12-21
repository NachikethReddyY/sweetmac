import {chromium} from 'playwright'
import assert from 'node:assert/strict'
const browser = await chromium.launch({executablePath:process.env.CHROME})
try {
 for (const width of [1440,390,320]) {
  const page = await browser.newPage({viewport:{width,height:950},reducedMotion:'reduce'})
  page.on('pageerror',e=>console.error(e))
  await page.goto(new URL('../site/index.html',import.meta.url).href)
  await page.evaluate(()=>document.fonts.ready)
  await page.screenshot({path:'/tmp/sweet-site-'+width+'.png'})
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),width)
  for(const tab of ['Image text','Collections','Search']){
   await page.getByRole('button',{name:tab,exact:true}).click()
   await page.locator('#showcase img').evaluate(i=>i.decode())
  }
  await page.getByText('Installation help').click()
  await page.waitForFunction(()=>document.querySelector('#install').open,null,{timeout:3000})
  await page.locator('#play').click()
  await page.waitForFunction(()=>document.querySelector('video').currentTime>0.1,null,{timeout:5000})
  await page.locator('#play').click()
  const download=page.waitForEvent('download',{timeout:5000})
  await page.getByText('Download for Mac').click()
  assert.equal(await (await download).failure(),null)
  await page.close()
  console.log('Passed at '+width)
 }
} finally {await browser.close()}
