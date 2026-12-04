// اختبار شامل للكاشير وشاشة البسطة: دخول، وردية، بيع، خصم برمز المشرف، طلب موقع، سحب، إلغاء، بدون نت، إغلاق
// تشغيل: tests/e2e/db.sh  ثم  NODE_PATH=$(npm root -g) node tests/e2e/cashier.e2e.js
const { chromium } = require('playwright');
const { attach, q, rpc, PASS, startDb } = require('./harness');
const APP = 'https://app.foolwnar.com';
let passed = 0;
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); passed++; console.log('  ✔ ' + m); };
const sleep = ms => new Promise(r => setTimeout(r, ms));
async function until(fn, m, ms = 8000) { const t = Date.now(); while (Date.now() - t < ms) { if (await fn()) return ok(true, m); await sleep(150); } ok(false, m); }
const IRBID = () => q(`select id from app.locations where code='irbid'`);

let pg;
(async () => {
  pg = await startDb();
  const browser = await chromium.launch();
  const errors = [];
  const ctx = await browser.newContext({ viewport: { width: 1366, height: 820 } });
  const net = await attach(ctx);
  const page = await ctx.newPage();
  page.on('pageerror', e => errors.push('pageerror: ' + e.message));
  page.on('console', m => { if (m.type() === 'error' && !/fonts|favicon|Failed to load resource/.test(m.text())) errors.push('console: ' + m.text()); });
  // أي طلب فشل لازم يكون متوقع (كلمة السر الغلط بالاختبار)
  page.on('response', r => { if (r.status() >= 400 && !(r.url().includes('/auth/v1/token') && r.status() === 400)) errors.push('http ' + r.status() + ' ' + r.url()); });
  page.on('dialog', d => d.accept());

  console.log('دخول');
  await page.goto(APP + '/');
  await page.fill('#lUser', 'sami'); await page.fill('#lPass', 'wrong-pass'); await page.click('#lGo');
  await until(async () => (await page.textContent('#lMsg')).includes('غلط'), 'wrong password is refused with a clear message');
  await page.fill('#lPass', PASS); await page.click('#lGo');
  await page.waitForSelector('#tiles a');
  const tiles = await page.$$eval('#tiles a:not(.soon) span', a => a.map(x => x.textContent));
  ok(tiles.includes('الكاشير') && tiles.includes('شاشة البسطة') && !tiles.includes('المستودع'), 'cashier sees only cashier + station tiles: ' + tiles.join('، '));

  console.log('الكاشير');
  await page.click('a[href="/cashier.html"]');
  await page.waitForURL(/cashier\.html/);
  await until(async () => (await page.textContent('#hBranch')).includes('إربد'), 'branch comes from the account (فرع إربد مول)');
  await until(async () => (await page.$$('#items [data-i]')).length > 40, 'menu loaded from database');
  ok(!(await page.textContent('#items')).includes('زنجر'), 'Amman-only items (زنجر) hidden in Irbid');
  await page.click('#bOpen'); await page.fill('#osCash', '10'); await page.click('#osOk');
  await until(async () => q(`select count(*) from app.shifts where status='open'`) === '1', 'shift opened on server');

  const falafel = page.locator('.vgrp', { hasText: 'ساندويش فلافل' }).first().locator('.vbtn', { hasText: 'عادي' });
  ok((await falafel.textContent()).includes('0.35'), 'falafel sandwich (عادي) price is 0.35 on the counter');
  await falafel.click(); await falafel.click(); await falafel.click();
  ok((await page.textContent('#tTot')).trim() === '1.05', 'cart total 3 × 0.35 = 1.05');
  await page.fill('#cashIn', '5'); await page.click('#pCash');
  await until(async () => q(`select total from app.sales where local_no=1`) === '1.050', 'cash sale saved on server with server price (1.05)');
  ok((await page.frameLocator('#printFrame').locator('body').textContent()).includes('1.05'), 'receipt printed');

  console.log('خصم برمز المشرف');
  await falafel.click(); await falafel.click();
  await page.click('#bDisc');
  await page.fill('#pinIn', '0000'); await page.click('#pinOk');
  await until(async () => (await page.textContent('#toast')).includes('غلط'), 'wrong supervisor PIN refused');
  await page.fill('#pinIn', '7391'); await page.click('#pinOk');
  await page.waitForSelector('#dAmt');
  await page.fill('#dAmt', '0.2'); await page.fill('#dWhy', 'زبون دائم'); await page.click('#dOk');
  ok((await page.textContent('#tTot')).trim() === '0.50', 'discount applied (0.70 − 0.20)');
  await page.click('#pVisa'); await page.click('#payOk');
  await until(async () => q(`select total||'|'||discount||'|'||payment_code||'|'||approved_by from app.sales where local_no=2`) === '0.500|0.200|visa|00000000-0000-0000-0000-0000000000d1',
    'discounted visa sale saved with supervisor as approver');

  console.log('طلب من الموقع');
  const r = rpc(null, 'public_place_order_v5', { p: { branch: 'irbid', ref: 'FN-1234', pay: 'cliq', name: 'زبون تجربة', phone: '0791112233', type: 'delivery',
    address: 'إربد – شارع الجامعة', consent: true, lines: [{ category: 'الساندويشات', name: 'ساندويش فلافل', variant: 'كعك', qty: 2, note: 'بدون بصل' }] } });
  ok(r.status === 200, 'customer places an order from the website (anon)');
  await page.click('#bWeb');
  await page.click('#wRef');
  await until(async () => (await page.textContent('#webList')).includes('FN-1234'), 'web order appears at the cashier with its number');
  const card = await page.textContent('#webList');
  ok(card.includes('بدون بصل') && card.includes('ساندويش فلافل – كعك') && card.includes('0791112233') && card.includes('كليك'), 'web order shows items, notes, phone and CliQ');
  await page.click('[data-wa="0"]');
  await until(async () => q(`select x.source||'|'||x.total||'|'||x.payment_code||'|'||w.status from app.sales x join app.web_orders w on w.id=x.web_order_id`) === 'web|1.000|click|accepted',
    'accepting creates one web sale at order prices (2 × 0.50, CliQ)');
  const rec = await page.frameLocator('#printFrame').locator('body').textContent();
  ok(rec.includes('بدون بصل') && rec.includes('FN-1234'), 'web order receipt printed with items and order number');

  console.log('سحب وإيداع');
  await page.click('#bExp');
  await page.selectOption('#exCat', 'خبز'); await page.fill('#exAmt', '3'); await page.fill('#exNote', '16 ربطة'); await page.click('#exOk');
  await until(async () => q(`select count(*) from app.cash_moves`) === '1', 'small withdrawal saved without PIN');
  await page.click('#bExp');
  await page.selectOption('#exCat', 'غاز'); await page.fill('#exAmt', '25'); await page.fill('#exNote', 'جرة غاز'); await page.click('#exOk');
  await page.waitForSelector('#pinIn'); await page.fill('#pinIn', '7391'); await page.click('#pinOk');
  await until(async () => q(`select approved_by from app.cash_moves where amount=25`) === '00000000-0000-0000-0000-0000000000d1', 'withdrawal over limit needs and records supervisor PIN');

  console.log('إلغاء طلب');
  await page.click('#bRecent');
  await page.locator('[data-vd]').last().click();
  await page.waitForSelector('#pinIn'); await page.fill('#pinIn', '7391'); await page.click('#pinOk');
  await page.waitForSelector('#tpIn'); await page.fill('#tpIn', 'الزبون غيّر رأيه'); await page.click('#tpOk');
  await until(async () => q(`select count(*) from app.sales where status='void'`) === '1', 'void with supervisor PIN saved on server');

  console.log('بدون نت');
  net.down = true;
  await falafel.click(); await page.click('#pCash');
  await until(async () => (await page.textContent('#hNet')).includes('بانتظار الرفع: 1'), 'offline sale is kept in the queue');
  ok(q(`select count(*) from app.sales where local_no=4`) === '0', 'nothing reached the server while offline');
  net.down = false;
  await page.evaluate(() => sync());
  await until(async () => q(`select count(*) from app.sales where local_no=4`) === '1', 'queued sale uploaded once when the connection is back');

  console.log('شاشة البسطة');
  const ctx2 = await browser.newContext({ viewport: { width: 1200, height: 800 } });
  await attach(ctx2);
  const st = await ctx2.newPage();
  st.on('pageerror', e => errors.push('station pageerror: ' + e.message));
  await st.goto(APP + '/');
  await st.fill('#lUser', 'sami'); await st.fill('#lPass', PASS); await st.click('#lGo');
  await st.waitForSelector('#tiles a');
  await st.goto(APP + '/station.html');
  await until(async () => (await st.$$('.card')).length >= 3, 'station lists the branch orders');
  await st.waitForTimeout(4500);
  ok(!(await st.frameLocator('#printFrame').locator('body').textContent().catch(() => '')).includes('إلغاء'), 'station does not reprint old cancellations on first start');
  await falafel.click(); await page.click('#pCash');
  await until(async () => q(`select count(*) from app.sales where local_no=5`) === '1', 'cashier sale #5 reached the server');
  await until(async () => (await st.frameLocator('#printFrame').locator('body').textContent().catch(() => '')).includes('<span class="no">5</span>') ||
    (await st.frameLocator('#printFrame').locator('.no').textContent().catch(() => '')).trim() === '5', 'order #5 auto-prints on the بسطة printer', 12000);
  await until(async () => (await st.$$eval('.card .no', a => a.map(x => x.textContent.trim()))).includes('5'), 'station shows the new order card #5');
  await st.click('#bTest');
  await until(async () => (await st.frameLocator('#printFrame').locator('body').textContent()).includes('طباعة تجريبية'), 'test print works');

  console.log('إغلاق الوردية');
  await page.click('#bClose');
  await page.fill('#csCash', '20'); await page.click('#csOk');
  await until(async () => q(`select status from app.shifts`) === 'closed', 'shift closed on server');
  const s = q(`select opening_cash||'|'||expected_cash||'|'||cash_diff from app.shifts`);
  // كاش: 1.05 + 0.35 (بدون نت) + 0.35 (البسطة) ؛ الإيداع 0 ؛ السحب 3 + 25 ؛ الملغي: أول طلب (1.05)
  console.log('    shift:', s);
  ok(q(`select count(*) from app.journal_lines l join app.shifts s on s.journal_id=l.entry_id`) !== '0', 'shift journal entry posted');
  ok(q(`select sum(debit)=sum(credit) from app.journal_lines`) === 't', 'accounting entries balance (debit = credit)');

  ok(errors.length === 0, 'no page errors / CSP violations' + (errors.length ? ':\n' + errors.join('\n') : ''));
  await page.screenshot({ path: '/tmp/fn-e2e/cashier.png' });
  await st.screenshot({ path: '/tmp/fn-e2e/station.png' });
  await browser.close();
  console.log(`\nALL ${passed} E2E CHECKS PASSED`);
  pg.kill();
})().catch(async e => { console.error(e.message); if (pg) pg.kill(); process.exit(1); });
