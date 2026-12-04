// بيشغّل صفحات app.foolwnar.com الحقيقية (من نفس _worker.js اللي بينرفع) بمتصفح،
// ويحوّل طلباتها لـ Supabase على قاعدة Postgres محلية (نفس الهجرات والدوال) بدل الحية.
// هيك بنختبر الواجهة + الدوال مع بعض بدون ما نلمس بيانات المطعم.
const { execFileSync } = require('child_process');
const path = require('path');
const SB = 'https://btlwazlwdqmuwfbisnik.supabase.co';
const PASS = 'pass1234';

function psql(sql) {
  try {
    return { out: execFileSync('psql', ['-h', '/tmp/fn-e2e', '-p', '54330', '-U', 'postgres', '-d', 'postgres', '-AtqX', '-v', 'ON_ERROR_STOP=1', '-c', sql],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim() };
  } catch (e) {
    const m = String(e.stderr || e.message).match(/ERROR:\s+(.*)/);
    return { err: m ? m[1].trim() : String(e.stderr || e.message) };
  }
}
const q = s => psql(s).out;
const lit = v => {
  if (v === null || v === undefined) return 'NULL';
  const s = typeof v === 'object' ? JSON.stringify(v) : String(v);
  return '$fnq$' + s + '$fnq$';
};
function asUser(uid, body) {
  return `begin; set local role ${uid ? 'authenticated' : 'anon'}; set local request.jwt.claim.sub = '${uid || ''}'; ${body}; commit;`;
}
const sigCache = {};
function sig(fn) {
  if (!sigCache[fn]) {
    const r = q(`select coalesce(array_to_json(proargnames)::text,'[]') || '|' || coalesce((select json_agg(format_type(t,null))::text from unnest(proargtypes::oid[]) t),'[]') || '|' || proretset from pg_proc where pronamespace='app'::regnamespace and proname='${fn.replace(/\W/g, '')}' limit 1`);
    if (!r) return null;
    const [names, types, set] = r.split('|');
    sigCache[fn] = { names: JSON.parse(names), types: JSON.parse(types), set: set === 't' || set === 'true' };
  }
  return sigCache[fn];
}
function rpc(uid, fn, args) {
  const s = sig(fn);
  if (!s) return { status: 404, body: { message: 'function not found: ' + fn } };
  const parts = Object.entries(args || {}).map(([k, v]) => {
    const i = s.names.indexOf(k); if (i < 0) return null;
    return `${k} => ${lit(v)}::${s.types[i]}`;
  }).filter(Boolean).join(', ');
  const call = `app.${fn}(${parts})`;
  const sel = s.set ? `select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from ${call} t` : `select to_jsonb(${call})`;
  const r = psql(asUser(uid, sel));
  if (r.err) return { status: /FORBIDDEN|permission denied/.test(r.err) ? 403 : 400, body: { message: r.err } };
  return { status: 200, body: r.out === '' ? null : JSON.parse(r.out) };
}
function where(params) {
  const w = [];
  for (const [k, v] of params) {
    if (['select', 'order', 'limit'].includes(k)) continue;
    const m = v.match(/^(eq|neq|gt|lt)\.(.*)$/); if (!m) continue;
    w.push(`${k.replace(/\W/g, '')} ${{ eq: '=', neq: '<>', gt: '>', lt: '<' }[m[1]]} ${lit(m[2])}`);
  }
  return w.length ? ' where ' + w.join(' and ') : '';
}
function table(uid, method, tbl, params, body) {
  tbl = tbl.replace(/\W/g, '');
  if (method === 'GET') {
    const cols = (params.get('select') || '*').split(',').map(c => c.replace(/[^\w*]/g, '')).join(',');
    const ord = params.get('order') ? ' order by ' + params.get('order').replace(/[^\w,.]/g, '').replace(/\.(asc|desc)/g, ' $1') : '';
    const r = psql(asUser(uid, `select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from (select ${cols} from app.${tbl}${where(params)}${ord}) t`));
    return r.err ? { status: 400, body: { message: r.err } } : { status: 200, body: JSON.parse(r.out) };
  }
  if (method === 'PATCH') {
    const sets = Object.entries(body).map(([k, v]) => `${k.replace(/\W/g, '')} = ${lit(v)}`).join(', ');
    const r = psql(asUser(uid, `with u as (update app.${tbl} set ${sets}${where(params)} returning *) select coalesce(jsonb_agg(to_jsonb(u)),'[]'::jsonb) from u`));
    return r.err ? { status: /permission|policy/.test(r.err) ? 403 : 400, body: { message: r.err } } : { status: 200, body: JSON.parse(r.out) };
  }
  return { status: 405, body: { message: 'method' } };
}

async function attach(context, opts = {}) {
  // الـ worker ملف ESM؛ بننسخه بامتداد .mjs عشان node يقرأه
  const fs = require('fs'); fs.copyFileSync(path.resolve(__dirname, '../../dist/site/_worker.js'), '/tmp/fn-e2e/worker.mjs');
  const worker = (await import('/tmp/fn-e2e/worker.mjs?' + Date.now())).default;
  const state = { down: false, calls: [] };
  await context.route('https://fonts.googleapis.com/**', r => r.fulfill({ status: 200, contentType: 'text/css', body: '' }));
  await context.route(/https:\/\/(app\.)?foolwnar\.com\/.*/, async route => {
    const res = await worker.fetch(new Request(route.request().url(), { method: route.request().method() }));
    const headers = {}; res.headers.forEach((v, k) => headers[k] = v);
    route.fulfill({ status: res.status, headers, body: Buffer.from(await res.arrayBuffer()) });
  });
  await context.route(SB + '/**', async route => {
    const req = route.request(), u = new URL(req.url());
    if (state.down) return route.abort('internetdisconnected');
    const auth = req.headers()['authorization'] || '';
    const uid = (auth.match(/tok-([0-9a-f-]{36})/) || [])[1] || null;
    const json = (status, body) => route.fulfill({ status, contentType: 'application/json', body: body === undefined ? '' : JSON.stringify(body),
      headers: { 'access-control-allow-origin': '*' } });
    let body = {}; try { body = JSON.parse(req.postData() || '{}'); } catch (e) {}
    const p = u.pathname;
    state.calls.push(req.method() + ' ' + p);
    if (p === '/auth/v1/token') {
      if (u.searchParams.get('grant_type') === 'refresh_token') { const id = body.refresh_token.slice(2); return json(200, { access_token: 'tok-' + id, refresh_token: 'r-' + id, expires_in: 3600, user: { id } }); }
      const user = String(body.email || '').split('@')[0];
      const id = q(`select id from app.profiles where username = ${lit(user)}`);
      if (!id || body.password !== PASS) return json(400, { error: 'invalid_grant', error_description: 'Invalid login credentials' });
      return json(200, { access_token: 'tok-' + id, refresh_token: 'r-' + id, expires_in: 3600, user: { id } });
    }
    if (p === '/auth/v1/logout') return json(204);
    if (p.startsWith('/rest/v1/rpc/')) { const r = rpc(uid, p.slice(13), body); return json(r.status, r.body); }
    if (p.startsWith('/rest/v1/')) { const r = table(uid, req.method(), p.slice(9), u.searchParams, body); return json(r.status, r.body); }
    return json(404, { message: 'not mocked: ' + p });
  });
  return state;
}
// postgres كعملية تابعة للاختبار (البيئة بتقتل العمليات اليتيمة)
async function startDb() {
  const { spawn } = require('child_process'), fs = require('fs');
  const bin = fs.readdirSync('/usr/lib/postgresql').sort().pop();
  const pg = spawn('runuser', ['-u', 'postgres', '--', `/usr/lib/postgresql/${bin}/bin/postgres`, '-D', '/tmp/fn-e2e/db', '-k', '/tmp/fn-e2e', '-p', '54330', '-c', "listen_addresses="],
    { stdio: 'ignore' });
  for (let i = 0; i < 100; i++) { if (psql('select 1').out === '1') return pg; await new Promise(r => setTimeout(r, 100)); }
  throw new Error('db did not start');
}
module.exports = { attach, q, psql, rpc, PASS, startDb };
