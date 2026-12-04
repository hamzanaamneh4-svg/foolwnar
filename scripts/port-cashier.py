#!/usr/bin/env python3
"""يحوّل «كاشير فول ونار – نسخة 4» (تصميم حمزة) من Google Sheets للقاعدة المركزية.
الشكل والتصميم وطريقة الشغل نفسها؛ اللي بيتغيّر «التوصيلات» بس:
  • الدخول بحساب الموظف (بدل اسم مكتوب) والفرع من صلاحياته
  • المنيو والأسعار من القاعدة، والبيع/السحب/الإغلاق بيرتفع للقاعدة (بيشتغل بدون نت وبيرفع لما يرجع)
  • «رمز المدير» صار رمز شخصي لكل مشرف بيتحقق منه السيرفر (بدل 1234 بالجهاز)
  • طلبات الموقع بأصنافها الحقيقية، والاستلام بيصير بيع بنفس أسعار الطلب
الاستخدام: port-cashier.py <ملف حمزة الأصلي> <الناتج>"""
import re, sys

src, dst = sys.argv[1], sys.argv[2]
s = open(src, encoding="utf-8").read()

def rep(old, new, count=1):
    global s
    n = s.count(old)
    if n != count:
        sys.exit(f"pattern found {n}x (expected {count}): {old[:80]!r}")
    s = s.replace(old, new)

def func(name, new):
    """يستبدل دالة كاملة: من 'function name(' لحد الدالة/القسم اللي بعدها"""
    global s
    m = re.search(r"^(?:async )?function " + re.escape(name) + r"\(.*?(?=^(?:async )?function |^/\* =|^const |^let |^\$\()", s, re.S | re.M)
    if not m:
        sys.exit("function not found: " + name)
    s = s[:m.start()] + new.strip("\n") + "\n" + s[m.end():]

# ---------------------------------------------------------------- الرأس
rep('<title>كاشير فول ونار</title>', '<title>كاشير فول ونار</title>\n<meta name="robots" content="noindex, nofollow">\n<link rel="icon" href="/logo.jpg">')
rep('<button class="hbtn" id="bSet">⚙️</button>',
    '<button class="hbtn" id="bSet">⚙️</button>\n  <button class="hbtn" id="bOut" title="خروج من الحساب">🚪</button>')
rep('افتح وردية باسمك عشان تبلش البيع', 'افتح ورديتك عشان تبلش البيع')
rep('<script>\n/* ============ أساسيات ============ */',
    '<script src="/sb.js"></script>\n<script>\nSB.requireLogin();\n/* ============ أساسيات ============ */')
# كل موظف إله تخزين منفصل على الجهاز (ورديته وطابوره)
rep("localStorage.getItem('fn2_' + k)", "localStorage.getItem(LSP + k)")
rep("localStorage.setItem('fn2_' + k, JSON.stringify(v))", "localStorage.setItem(LSP + k, JSON.stringify(v))")
rep("const LS = {", "const LSP = 'fn3_' + SB.userId + '_';\nconst LS = {")

# ---------------------------------------------------------------- الثوابت والإعدادات
a = s.index("const BRANCHES = {")
b = s.index("let menu = LS.get('menu'")
s = s[:a] + r"""// الفرع والإعدادات والصلاحيات من السيرفر (ومحفوظة على الجهاز عشان يشتغل بدون نت)
let BOOT = LS.get('boot', null);
let LOC = LS.get('loc', null);          // {id, code, name}
let BRS = LS.get('brs', []);            // الفروع المسموحة لهالموظف
const LOCAL_DEF = { copies: 1, autoPrint: true, poll: 20 };
function serverSettings() {
  const x = (BOOT && BOOT.settings) || {};
  return { header: x.header || 'مطعم فول ونار', footer: x.footer || 'صحتين وعافية – نوّرتونا',
    resetHour: x.reset_hour == null ? 6 : +x.reset_hour, expLimit: x.exp_limit == null ? 20 : +x.exp_limit, blind: x.blind !== false };
}
let S = Object.assign({}, LOCAL_DEF, LS.get('settings', {}), serverSettings());
const can = k => !!(BOOT && BOOT.perms && BOOT.perms.includes(k));
const PAYS = () => (BOOT && BOOT.payments) || [{ code: 'cash', name: 'كاش', kind: 'cash' }, { code: 'visa', name: 'فيزا', kind: 'bank' }, { code: 'click', name: 'كليك', kind: 'bank' }];
const appList = () => PAYS().filter(p => p.kind === 'app').map(p => p.name);
const payCode = n => (PAYS().find(p => p.name === n) || {}).code;
const isApp = p => p && !['كاش', 'فيزا', 'كليك'].includes(p);
const payLbl = o => isApp(o.pay) ? o.pay + ' (ذمم)' : o.pay;
const catsOf = k => ((BOOT && BOOT.cats) || []).filter(c => c.kind === k);
const DEP_CATS = () => catsOf('deposit').map(c => c.name);
const EXP_CATS = () => catsOf('withdraw').map(c => c.name);
const needsApproval = n => catsOf('withdraw').some(c => c.name === n && c.approval);
const TYPE_CODE = { 'صالة': 'dine_in', 'سفري': 'takeaway', 'توصيل': 'delivery' };
""" + s[b:]
rep("let menu = LS.get('menu', { items: [], at: 0, src: '' });", "let menu = LS.get('menu', { items: [], at: 0, src: '', loc: '' });")
rep("const uid = p => (p || '') + BRANCHES[S.branch].code + Date.now().toString(36).toUpperCase() + Math.random().toString(36).slice(2, 5).toUpperCase();",
    "const uid = () => SB.uuid();")
rep("const branch = () => BRANCHES[S.branch];",
    "const branch = () => LOC ? { name: LOC.name, key: LOC.code } : { name: '—', key: '' };")
rep("let webOrders = [], curCat = 'الكل', online = navigator.onLine, lastErr = '';",
    "let webOrders = [], curCat = 'الكل', online = navigator.onLine, lastErr = '';\nlet failed = LS.get('failed', []);")

# ---------------------------------------------------------------- رمز المدير
func("askPin", r"""
// «رمز المدير»: إذا الموظف نفسه معه الصلاحية بيمشي، وإلا المشرف بيكتب رمزه الشخصي والسيرفر بيتحقق ويعطي موافقة لمرة وحدة
function askPin(perm, cb, title) {
  if (can(perm)) return cb(null);
  if (!navigator.onLine) return toast('رمز المدير بدّه نت – ارجع جرّب لما يرجع الاتصال', 'err');
  modal(`<h3>${esc(title || 'رمز المدير')}</h3><input id="pinIn" type="password" inputmode="numeric" class="big" autofocus autocomplete="off">
  <div class="row"><button class="btn gold" id="pinOk">تأكيد</button><button class="btn" onclick="closeModal()">إلغاء</button></div>`);
  const go = async () => {
    const pin = latin($('#pinIn').value.trim()); if (!pin) return;
    $('#pinOk').disabled = true;
    try {
      const id = await SB.rpc('pos_approve', { p_location: LOC.id, p_perm: perm, p_pin: pin });
      if (id) { closeModal(); cb(id); return; }
      toast('الرمز غلط', 'err'); $('#pinIn').value = '';
    } catch (e) { toast(e.message, 'err'); }
    if ($('#pinOk')) $('#pinOk').disabled = false;
  };
  $('#pinOk').onclick = go; $('#pinIn').onkeydown = e => { if (e.key === 'Enter') go(); };
}
""")

# ---------------------------------------------------------------- المزامنة
func("enqueue", r"""
function enqueue(rec) {
  rec.qid = uid();
  queue.push(rec); LS.set('queue', queue); renderNet(); setTimeout(sync, 200);
}
// كل نوع عملية والدالة اللي بترفعه (كلها آمنة لو انبعتت مرتين)
const SYNC = {
  shiftOpen: r => SB.rpc('pos_open_shift2', { p: r.p }),
  sale: r => SB.rpc('pos_record_sale2', { p: r.p }),
  void: r => SB.rpc('pos_void_sale2', { p: r.p }),
  webAccept: r => SB.rpc('pos_accept_web_order', { p: r.p }),
  webReject: r => SB.rpc('pos_reject_web_order', { p_id: r.id, p_reason: r.reason }),
  expense: r => SB.rpc('pos_cash_move2', { p: r.p }),
  expenseVoid: r => SB.rpc('pos_void_cash_move', { p: r.p }),
  shiftClose: r => SB.rpc('pos_close_shift2', { p: r.p }),
};
""")
func("sync", r"""
async function sync() {
  if (syncing || !queue.length) return renderNet();
  syncing = true;
  while (queue.length) {
    const r = queue[0];
    try {
      await (SYNC[r.type] || (() => Promise.reject(new SB.SbError('نوع عملية مش معروف', 400))))(r);
      online = true; lastErr = '';
    } catch (e) {
      if (e.network || e.status >= 500 || e.status === 401 || e.status === 408 || e.status === 429) {
        online = !e.network; lastErr = e.message;
        if (e.status === 401) sessionExpired();
        break;                                    // مشكلة مؤقتة: بنضل محتفظين بالعملية ونرجع نجرب
      }
      // رفض دائم من السيرفر: بنحفظها للمراجعة وبنكمّل عشان ما توقف باقي الطابور
      failed.push(Object.assign({}, r, { error: e.message, at: Date.now() })); failed = failed.slice(-100); LS.set('failed', failed);
      toast('عملية ما انقبلت بالسيرفر: ' + e.message, 'err');
    }
    queue.shift(); LS.set('queue', queue);
  }
  syncing = false; renderNet();
}
function sessionExpired() {
  modal(`<h3>انتهت الجلسة</h3><div style="color:var(--mute)">كل شغلك محفوظ على الجهاز وبيرتفع لحاله بعد ما تسجّل دخول.</div>
    <div class="row"><a class="btn gold" href="/?next=cashier.html" style="text-decoration:none">تسجيل دخول</a></div>`);
}
""")
func("renderNet", r"""
function renderNet() {
  const n = $('#hNet');
  n.innerHTML = `<span class="dot ${online && !lastErr ? '' : 'off'}"></span>${online && !lastErr ? 'متصل' : 'بدون نت'}${queue.length ? ' · بانتظار الرفع: ' + queue.length : ''}${failed.length ? ' · <b style="color:var(--err)">مرفوض: ' + failed.length + '</b>' : ''}`;
  n.title = lastErr;
}
""")

# ---------------------------------------------------------------- المنيو من القاعدة
for f in ("parseCSV", "parseMenuRows", "manualItems"):
    func(f, "")
func("loadMenu", r"""
async function loadMenu(manual) {
  if (!LOC) return renderMenu();
  try {
    const rows = await SB.rpc('pos_menu', { p_location: LOC.id });
    const items = rows.filter(r => r.available && +r.price > 0)
      .map(r => ({ id: r.id, name: r.variant ? r.name + ' – ' + r.variant : r.name, price: +r.price, cat: r.category }));
    menu = { items, at: Date.now(), src: 'المنيو المركزي', loc: LOC.id }; LS.set('menu', menu);
    online = true;
    if (manual) toast('تحدّث المنيو: ' + items.length + ' صنف');
  } catch (e) {
    if (e.network) online = false;
    if (manual) toast(menu.items.length ? 'ما قدرت أحدّث – شغال على آخر نسخة محفوظة' : e.message, 'err');
  }
  renderMenu(); renderNet();
}
""")
rep("'المنيو فاضي – اكبس \"تحديث المنيو\" أو شيك الإعدادات ⚙️'", "'المنيو فاضي – اكبس \"تحديث المنيو\"'")
func("addItem", r"""
function addItem(it) {
  const l = cart.lines.find(x => x.id === it.id && !x.note);
  if (l) l.qty++; else cart.lines.push({ id: it.id, name: it.name, price: it.price, qty: 1, note: '' });
  renderCart();
}
""")
rep("function clearCart() { cart = { lines: [], type: cart.type, discount: 0, discReason: '', note: '' };",
    "function clearCart() { cart = { lines: [], type: cart.type, discount: 0, discReason: '', note: '', approval: null };")

# ---------------------------------------------------------------- البيع
rep("""    cashIn: pay === 'كاش' ? toNum($('#cashIn').value) : 0 };
  shift.orders.push(o); save();
  enqueue({ type: 'sale', order: o });""",
"""    cashIn: pay === 'كاش' ? toNum($('#cashIn').value) : 0 };
  shift.orders.push(o); save();
  enqueue({ type: 'sale', p: { client_id: o.id, shift: shift.id, order_type: TYPE_CODE[o.type] || 'takeaway', payment: payCode(pay),
    discount: o.discount, disc_reason: o.discReason, approval: o.discount ? cart.approval : null, ref, note: o.note,
    cash_in: o.cashIn || null, local_no: o.no, time: new Date(o.time).toISOString(),
    lines: o.lines.map(l => ({ menu_item_id: l.id, qty: l.qty, note: l.note })) } });""")
rep("""  askPin(() => {
    const t = totals();
    modal(`<h3>خصم على الطلب</h3>""", """  askPin('pos.discount', apr => {
    const t = totals();
    modal(`<h3>خصم على الطلب</h3>""")
rep("cart.discount = Math.min(a, t.sub); cart.discReason = why; closeModal(); renderCart();",
    "cart.discount = Math.min(a, t.sub); cart.discReason = why; cart.approval = apr; closeModal(); renderCart();")
rep("$('#dRm').onclick = () => { cart.discount = 0; cart.discReason = ''; closeModal(); renderCart(); };",
    "$('#dRm').onclick = () => { cart.discount = 0; cart.discReason = ''; cart.approval = null; closeModal(); renderCart(); };")

# ---------------------------------------------------------------- الوردية
func("openShiftFlow", r"""
function openShiftFlow() {
  if (!LOC || !BOOT) return toast('لازم نت أول مرة عشان نجيب بيانات الفرع', 'err');
  modal(`<h3>فتح وردية – ${esc(branch().name)}</h3><label>الكاشير</label><input value="${esc(BOOT.me.name)}" disabled>
    <label>الكاش الافتتاحي بالدرج (د.أ)</label><input id="osCash" inputmode="decimal" placeholder="0.00" autofocus>
    <div class="row"><button class="btn gold" id="osOk">فتح الوردية</button><button class="btn" onclick="closeModal()">رجوع</button></div>`);
  $('#osOk').onclick = async () => {
    const sh = { id: uid(), cashier: BOOT.me.name, openedAt: Date.now(), openCash: toNum($('#osCash').value), orders: [], expenses: [] };
    const p = { client_id: sh.id, location_id: LOC.id, opening_cash: sh.openCash, opened_at: new Date(sh.openedAt).toISOString() };
    $('#osOk').disabled = true;
    try { await SB.rpc('pos_open_shift2', { p }); online = true; }
    catch (e) {
      if (!e.network) { $('#osOk').disabled = false; return toast(e.message, 'err'); }
      enqueue({ type: 'shiftOpen', p });          // بدون نت: بتنفتح هون وبترتفع لما يرجع
    }
    shift = sh; save(); closeModal();
    renderShift(); toast('انفتحت الوردية – بالتوفيق ' + sh.cashier); pollWeb();
  };
}
""")
rep("""    enqueue({ type: 'shiftClose', summary: fin });""",
    """    enqueue({ type: 'shiftClose', p: { shift: shift.id, counted: fin.countedCash, visa: fin.visaMachine, notes: fin.notes } });""")
rep("الجهاز مش متصل هلأ أو في بيانات ما انرفعت. الإيميل رح يوصل لحاله أول ما يرجع النت – لا تسكّر المتصفح.",
    "الجهاز مش متصل هلأ أو في بيانات ما انرفعت. التقرير رح يوصل للإدارة لحاله أول ما يرجع النت – لا تسكّر المتصفح.")

# ---------------------------------------------------------------- السحب والإيداع
rep("<select id=\"exCat\">${(kind === 'سحب' ? EXP_CATS : DEP_CATS).map(",
    "<select id=\"exCat\">${(kind === 'سحب' ? EXP_CATS() : DEP_CATS()).map(")
rep("""  const record = (cat, amt, note, approved) => {
    const x = { id: uid('E'), time: Date.now(), kind, cat, amount: r3(amt), note, approved, status: 'ok' };
    shift.expenses.push(x); save(); closeModal(); enqueue({ type: 'expense', expense: x }); printExpense(x); renderShift();""",
"""  const record = (cat, amt, note, apr) => {
    const x = { id: uid(), time: Date.now(), kind, cat, amount: r3(amt), note, approved: !!apr, status: 'ok' };
    shift.expenses.push(x); save(); closeModal();
    enqueue({ type: 'expense', p: { client_id: x.id, shift: shift.id, kind: kind === 'إيداع' ? 'deposit' : 'withdraw', category: cat,
      amount: x.amount, note, approval: apr || null, time: new Date(x.time).toISOString() } });
    printExpense(x); renderShift();""")
rep("""    if (kind === 'سحب' && amt > S.expLimit) askPin(() => record(cat, amt, note, true), 'سحب فوق الحد – رمز المدير');
    else record(cat, amt, note, false);""",
"""    if (kind === 'سحب' && (amt > S.expLimit || needsApproval(cat))) askPin('pos.cash_approve', apr => record(cat, amt, note, apr), amt > S.expLimit ? 'سحب فوق الحد – رمز المدير' : cat + ' – رمز المدير');
    else record(cat, amt, note, null);""")
rep("""    askPin(() => { x.status = 'void'; save(); enqueue({ type: 'expense', expense: x }); renderShift(); toast('انلغت الحركة'); }, 'إلغاء حركة – رمز المدير');""",
    """    askPin('pos.cash_approve', apr => { x.status = 'void'; save(); enqueue({ type: 'expenseVoid', p: { client_id: x.id, approval: apr } }); renderShift(); toast('انلغت الحركة'); }, 'إلغاء حركة – رمز المدير');""")

# ---------------------------------------------------------------- إلغاء طلب
rep("""    askPin(() => textPrompt('سبب إلغاء طلب ' + o.no + ' (إجباري)', '', why => {
      if (!why) return toast('السبب إجباري – ما انلغى', 'err');
      o.status = 'void'; o.voidReason = why; save(); enqueue({ type: 'sale', order: o }); renderShift(); toast('انلغى طلب ' + o.no);
    }), 'إلغاء طلب – رمز المدير');""",
"""    askPin('pos.void', apr => textPrompt('سبب إلغاء طلب ' + o.no + ' (إجباري)', '', why => {
      if (!why) return toast('السبب إجباري – ما انلغى', 'err');
      o.status = 'void'; o.voidReason = why; save(); enqueue({ type: 'void', p: { client_id: o.id, reason: why, approval: apr } }); renderShift(); toast('انلغى طلب ' + o.no);
    }), 'إلغاء طلب – رمز المدير');""")

# ---------------------------------------------------------------- طلبات الموقع
func("pollWeb", r"""
async function pollWeb() {
  if (!shift || !LOC || !can('pos.web_orders')) return;
  try {
    const rows = await SB.rpc('pos_web_orders', { p_location: LOC.id, p_since: new Date(Date.now() - 12 * 3600e3).toISOString() });
    online = true;
    const handled = new Set(LS.get('handledWeb', []));
    webOrders = rows.filter(o => o.status === 'new' && !handled.has(o.id)).reverse();
    const fresh = webOrders.filter(o => !seenWeb.has(o.id));
    if (fresh.length) { fresh.forEach(o => seenWeb.add(o.id)); LS.set('seenWeb', [...seenWeb].slice(-500)); beep(); toast('🛵 وصل طلب جديد من المنيو الإلكتروني'); }
  } catch (e) { if (e.network) online = false; else if (e.status === 401) sessionExpired(); }
  renderNet(); renderWebBadge();
}
""")
func("webFlow", r"""
const webNo = o => o.client_ref || ('#' + o.order_no);
const webLine = l => l.name + (l.variant ? ' – ' + l.variant : '');
function webFlow() {
  if (!shift) return toast('افتح وردية أول', 'err');
  if (!can('pos.web_orders')) return toast('حسابك ما إله صلاحية طلبات الموقع', 'err');
  modal(`<h3>🛵 طلبات المنيو الإلكتروني – ${esc(branch().name)}</h3><div id="webList">${webOrders.length ? '' : '<div class="empty">ما في طلبات جديدة · بيتحدّث كل ' + S.poll + ' ثانية</div>'}</div>
    <div class="row"><button class="btn" id="wRef">↻ تحديث</button><button class="btn" onclick="closeModal()">إغلاق</button></div>`, true);
  $('#wRef').onclick = async () => { await pollWeb(); webFlow(); };
  $('#webList').innerHTML += webOrders.map((o, i) => {
    const kv = [['رقم الطلب', webNo(o)], ['الوقت', hm(o.created_at)], ['الاسم', o.customer_name], ['الهاتف', o.phone],
      ['الاستلام', o.order_type === 'delivery' ? 'توصيل' : 'استلام من المحل'], ['العنوان', o.address], ['الدفع', o.payment === 'cliq' ? 'كليك' : 'كاش'], ['ملاحظة', o.note]]
      .filter(([, v]) => v);
    return `<div class="card new"><div class="kv">${kv.map(([k, v]) => `<div>${esc(k)}</div><div>${k === 'الهاتف' ? `<a href="tel:${esc(v)}">${esc(v)}</a>` : esc(v)}</div>`).join('')}
      ${o.geo ? `<div>الموقع</div><div><a href="https://maps.google.com/?q=${encodeURIComponent(o.geo)}" target="_blank" rel="noopener">فتح على الخريطة 📍</a></div>` : ''}</div>
      <table class="t" style="margin-top:8px">${(o.lines || []).map(l => `<tr><td>${l.qty}× ${esc(webLine(l))}${l.note ? '<br><small>↳ ' + esc(l.note) + '</small>' : ''}</td><td>${fmt(l.qty * l.price)}</td></tr>`).join('')}
      <tr><td><b>الصافي</b></td><td><b>${fmt(o.total)}</b></td></tr></table>
      <div class="grid2" style="margin-top:10px"><div><label>الدفع</label><select id="wP${i}">${['كاش', 'كليك', 'فيزا'].map(p => `<option ${(o.payment === 'cliq' ? 'كليك' : 'كاش') === p ? 'selected' : ''}>${p}</option>`).join('')}</select></div></div>
      <div class="row"><button class="btn green" data-wa="${i}">✔ استلام وطباعة</button><button class="btn red" data-wr="${i}">رفض</button></div></div>`;
  }).join('');
  document.querySelectorAll('[data-wa]').forEach(b => b.onclick = () => acceptWeb(+b.dataset.wa));
  document.querySelectorAll('[data-wr]').forEach(b => b.onclick = () => {
    const o = webOrders[+b.dataset.wr];
    textPrompt('سبب رفض الطلب (رح ينحفظ)', '', why => { if (!why) return toast('السبب إجباري', 'err'); markWeb(o, 'مرفوض', why); });
  });
}
""")
func("markWeb", r"""
function markWeb(o, status, reason) {
  const h = LS.get('handledWeb', []); h.push(o.id); LS.set('handledWeb', h.slice(-500));
  if (status === 'مرفوض') enqueue({ type: 'webReject', id: o.id, reason: reason || '' });
  webOrders = webOrders.filter(x => x !== o); renderWebBadge(); closeModal();
}
""")
func("acceptWeb", r"""
function acceptWeb(i) {
  const o = webOrders[i], pay = $('#wP' + i).value;
  const info = [o.customer_name, o.phone, o.address, o.note].filter(Boolean);
  const ord = { id: uid(), no: nextNo(), time: Date.now(), type: o.order_type === 'delivery' ? 'توصيل' : 'سفري',
    pay, ref: webNo(o), lines: (o.lines || []).map(l => ({ id: l.menu_item_id, name: webLine(l), price: +l.price, qty: l.qty, note: l.note || '' })),
    subtotal: +o.total, discount: 0, discReason: '', total: +o.total, note: info.join(' · '), status: 'ok', source: 'web', webId: o.id };
  shift.orders.push(ord); save();
  enqueue({ type: 'webAccept', p: { id: o.id, client_id: ord.id, shift: shift.id, payment: payCode(pay), local_no: ord.no } });
  markWeb(o, 'مستلم', '');
  printReceipt(ord); renderShift(); toast('انستلم طلب الموقع – رقم ' + ord.no);
}
""")
rep("<div class=\"c n\">الكاشير: ${esc(shift ? shift.cashier : '')}${o.source === 'web' ? ' · طلب المنيو الإلكتروني' : ''}</div>",
    "<div class=\"c n\">الكاشير: ${esc(shift ? shift.cashier : '')}${o.source === 'web' ? ' · طلب المنيو الإلكتروني ' + esc(o.ref || '') : ''}</div>")

# ---------------------------------------------------------------- التقرير
rep("$('#bReport').onclick = () => S.blind ? askPin(reportFlow, 'التقرير – رمز المدير') : reportFlow();",
    "$('#bReport').onclick = () => S.blind ? askPin('pos.reports.view', reportFlow, 'التقرير – رمز المدير') : reportFlow();")
rep("""    <div class="row"><button class="btn" id="rCsv">⬇️ تنزيل CSV</button>""",
    """    ${failed.length ? `<h4 class="bad">عمليات رفضها السيرفر (${failed.length})</h4><table class="t">${failed.slice().reverse().map(f => `<tr><td>${tstr(f.at)}</td><td>${esc(f.type)}</td><td>${esc(f.error)}</td></tr>`).join('')}</table>` : ''}
    <div class="row"><button class="btn" id="rCsv">⬇️ تنزيل CSV</button>""")
rep("JSON.stringify({ settings: { ...S, pin: undefined }, shift, hist, queue }, null, 1)",
    "JSON.stringify({ branch: LOC, settings: S, shift, hist, queue, failed }, null, 1)")

# ---------------------------------------------------------------- الإعدادات
func("settingsFlow", r"""
function settingsFlow() {
  const srv = can('pos.settings');
  modal(`<h3>⚙️ الإعدادات</h3>
    <div class="grid2"><div><label>الفرع</label><select id="sBr" ${shift ? 'disabled' : ''}>${BRS.map(b => `<option value="${b.id}" ${LOC && b.id === LOC.id ? 'selected' : ''}>${esc(b.name)}</option>`).join('')}</select></div>
    <div><label>عدد نسخ الفاتورة</label><input id="sCp" value="${S.copies}" inputmode="numeric"></div>
    <div><label>طباعة تلقائية بعد الدفع</label><select id="sAp"><option value="1" ${S.autoPrint ? 'selected' : ''}>نعم</option><option value="0" ${S.autoPrint ? '' : 'selected'}>لا</option></select></div></div>
    ${shift ? '<div class="warn">تغيير الفرع بيصير بعد إغلاق الوردية.</div>' : ''}
    ${srv ? `<h3 style="margin-top:18px">إعدادات ${esc(branch().name)} (لكل أجهزة الفرع)</h3><div class="grid2">
      <div><label>حد السحب بدون رمز مدير</label><input id="sExp" value="${S.expLimit}" inputmode="decimal"></div>
      <div><label>ساعة تصفير أرقام الطلبات</label><input id="sRst" value="${S.resetHour}" inputmode="numeric"></div>
      <div><label>إخفاء المجاميع عن الكاشير</label><select id="sBl"><option value="1" ${S.blind ? 'selected' : ''}>نعم (إغلاق أعمى)</option><option value="0" ${S.blind ? '' : 'selected'}>لا</option></select></div></div>
      <label>رأس الفاتورة</label><input id="sHd" value="${esc(S.header)}"><label>ذيل الفاتورة</label><input id="sFt" value="${esc(S.footer)}">`
      : '<div style="color:var(--mute);margin-top:10px;font-size:13px">رأس الفاتورة وحد السحب وإخفاء المجاميع بيعدلهم المشرف من حسابه.</div>'}
    <div class="row"><button class="btn gold" id="sOk">حفظ</button><button class="btn" onclick="closeModal()">رجوع</button></div>`, true);
  $('#sOk').onclick = async () => {
    Object.assign(S, { copies: Math.min(3, Math.max(1, parseInt(latin($('#sCp').value)) || 1)), autoPrint: $('#sAp').value === '1' });
    LS.set('settings', { copies: S.copies, autoPrint: S.autoPrint, poll: S.poll });
    if (srv) {
      const body = { exp_limit: toNum($('#sExp').value), reset_hour: Math.min(12, Math.max(0, parseInt(latin($('#sRst').value)) || 0)),
        blind: $('#sBl').value === '1', header: $('#sHd').value.trim().slice(0, 60), footer: $('#sFt').value.trim().slice(0, 120) };
      try { await SB.update('pos_settings', 'location_id=eq.' + LOC.id, body); } catch (e) { return toast(e.message, 'err'); }
    }
    const nb = $('#sBr').value; closeModal(); toast('انحفظت الإعدادات');
    if (!shift && LOC && nb !== LOC.id) { setLoc(BRS.find(b => b.id === nb)); webOrders = []; renderWebBadge(); }
    boot();
  };
}
""")
rep("$('#bSet').onclick = () => (!S.scriptUrl && S.pin === DEF.pin) ? settingsFlow() : askPin(settingsFlow, 'رمز المدير للإعدادات');",
    "$('#bSet').onclick = () => askPin('pos.settings', settingsFlow, 'رمز المدير للإعدادات');")

# ---------------------------------------------------------------- التشغيل
rep("""renderShift(); renderMenu(); renderCart(); renderNet();
loadMenu(false); sync(); pollWeb();
if (!S.scriptUrl) setTimeout(settingsFlow, 400);""",
r"""$('#bOut').onclick = async () => {
  if (queue.length) return toast('في ' + queue.length + ' عملية لسا ما ارتفعت – استنى النت قبل الخروج', 'err');
  if (shift && !confirm('ورديتك لسا مفتوحة. بدك تطلع من الحساب؟ (الوردية بتضل مفتوحة)')) return;
  await SB.logout(); location.replace('/');
};
function setLoc(l) {
  LOC = { id: l.id, code: l.code, name: l.name }; LS.set('loc', LOC);
  if (menu.loc !== LOC.id) { menu = { items: [], at: 0, src: '', loc: LOC.id }; LS.set('menu', menu); }
}
function chooseBranch(list) {
  modal(`<h3>اختار الفرع لهالجهاز</h3><div class="appg">${list.map(b => `<button class="appb" data-b="${b.id}">${esc(b.name)}</button>`).join('')}</div>`);
  document.querySelectorAll('[data-b]').forEach(x => x.onclick = () => { setLoc(list.find(b => b.id === x.dataset.b)); closeModal(); boot(); });
}
// بيجيب الفرع والإعدادات والصلاحيات من السيرفر؛ بدون نت بيشتغل على آخر نسخة محفوظة
async function boot() {
  try {
    const [perms, locs] = await Promise.all([SB.rpc('my_permissions'),
      SB.select('locations', 'select=id,code,name&kind=eq.branch&active=eq.true&order=sort')]);
    const sell = perms.filter(p => p.permission_key === 'pos.sell');
    BRS = locs.filter(l => sell.some(p => !p.location_id || p.location_id === l.id)); LS.set('brs', BRS);
    if (!BRS.length) {
      $('#noShift').innerHTML = '<h2>حسابك ما إله صلاحية كاشير</h2><div style="color:var(--mute)">احكي مع المدير يعطيك صلاحية على فرعك</div><a class="btn" href="/" style="text-decoration:none">رجوع</a>';
      $('#noShift').classList.add('show'); return;
    }
    if (!LOC || !BRS.some(l => l.id === LOC.id)) {
      if (shift) { /* وردية محلية من فرع ما عاد مسموح: بنخليها لحد ما تتسكّر */ }
      else if (BRS.length === 1) setLoc(BRS[0]); else return chooseBranch(BRS);
    }
    BOOT = await SB.rpc('pos_boot', { p_location: LOC.id }); LS.set('boot', BOOT);
    Object.assign(S, serverSettings());
    online = true;
    const os = BOOT.open_shift;
    if (os && !shift && os.client_id && os.location_id === LOC.id) {
      shift = { id: os.client_id, cashier: BOOT.me.name, openedAt: Date.parse(os.opened_at), openCash: +os.opening_cash, orders: [], expenses: [], restored: true };
      save(); toast('رجعنا ورديتك المفتوحة من السيرفر');
    }
  } catch (e) {
    if (!SB.session) return location.replace('/?next=cashier.html');
    if (e.network) online = false; else toast(e.message, 'err');
  }
  renderShift(); renderCart(); loadMenu(false); sync(); pollWeb();
}
renderShift(); renderMenu(); renderCart(); renderNet();
boot();""")
rep("setInterval(pollWeb, Math.max(15, +S.poll || 30) * 1000);", "setInterval(pollWeb, Math.max(15, +S.poll || 20) * 1000);")

# ---------------------------------------------------------------- فحص: ما ضل شي من التوصيلات القديمة
left = [w for w in ("scriptUrl", "csvUrl", "manualMenu", "S.pin", "DEF.", "BRANCHES", "S.branch", "S.apps", "order: o", "expense: x", "o.row", "o.fields")
        if w in s]
if left:
    sys.exit("leftovers: " + ", ".join(left))
open(dst, "w", encoding="utf-8").write(s)
print("ok ->", dst)
