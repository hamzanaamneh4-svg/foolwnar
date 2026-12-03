const {chromium}=require('playwright');(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:2010,height:800},deviceScaleFactor:2});
for(const f of ['main','amman']){await p.goto('file:///home/user/foolwnar/schedule/out-2026-12-05/'+f+'.html');await p.screenshot({path:'/home/user/foolwnar/schedule/out-2026-12-05/'+f+'.png',fullPage:true});}await b.close();})();
