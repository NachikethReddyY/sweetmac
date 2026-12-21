import {chromium} from 'playwright';
import {execFileSync} from 'node:child_process';
import {mkdirSync,readFileSync} from 'node:fs';
const browser=await chromium.launch({executablePath:process.env.CHROME});
const page=await browser.newPage({viewport:{width:1024,height:1024}});
await page.setContent('<style>body{margin:0}</style>'+readFileSync('../site/assets/sweetmac.svg','utf8'));
const base='../.build/Sweetmac.iconset';
mkdirSync(base,{recursive:true});
for(const n of [16,32,128,256,512]) for(const scale of [1,2]){
  await page.locator('svg').evaluate((el,size)=>el.style.width=size+'px',n*scale);
  await page.locator('svg').screenshot({path:base+'/icon_'+n+'x'+n+(scale===2?'@2x':'')+'.png',omitBackground:true});
}
await browser.close();
execFileSync('iconutil',['-c','icns',base,'-o','../Artwork/Sweetmac.icns']);
