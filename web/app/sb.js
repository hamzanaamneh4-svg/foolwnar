/* فول ونار – طبقة الاتصال بالقاعدة المركزية (تسجيل دخول الموظفين + الدوال)
   بدون مكتبات خارجية. الجلسة محفوظة على الجهاز وبتتجدد لحالها. */
(function () {
  const URL_ = 'https://btlwazlwdqmuwfbisnik.supabase.co';
  const KEY = 'sb_publishable_RNyFjlFWvsgX7IZ8aThqUw_ZAAUPKcD';   // مفتاح عام (مسموح يكون بالمتصفح)
  const DOMAIN = 'staff.foolwnar.com';
  const SK = 'fn-session';

  const ERR = [
    [/Invalid login credentials/i, 'اسم المستخدم أو كلمة السر غلط'],
    [/FORBIDDEN|permission denied|42501/i, 'ما عندك صلاحية لهاي العملية'],
    [/NO_OPEN_SHIFT|NO_SHIFT/, 'ما في وردية مفتوحة على السيرفر'],
    [/SHIFT_ALREADY_OPEN/, 'عندك وردية مفتوحة على جهاز ثاني – سكّرها أول'],
    [/SHIFT_CLOSED/, 'الوردية مسكّرة'],
    [/PIN_LOCKED/, 'محاولات كثيرة غلط – استنى 10 دقايق'],
    [/ALREADY_HANDLED/, 'الطلب انستلم أو انرفض من قبل'],
    [/JWT expired|jwt/i, 'انتهت الجلسة – سجّل دخول من جديد'],
    [/Failed to fetch|NetworkError|Load failed/i, 'ما في اتصال بالنت'],
  ];
  function friendly(msg) {
    msg = String(msg || '');
    for (const [re, t] of ERR) if (re.test(msg)) return t;
    const m = msg.match(/^(?:BAD_INPUT|NOT_FOUND|RATE_LIMIT)[:\s]*(.*)$/);
    return m ? (m[1] || 'بيانات غلط') : (msg || 'صار خطأ');
  }
  class SbError extends Error {
    constructor(raw, status) { super(friendly(raw)); this.raw = String(raw || ''); this.status = status || 0; }
    get network() { return this.status === 0; }
  }

  const load = () => { try { return JSON.parse(localStorage.getItem(SK)); } catch (e) { return null; } };
  let session = load();
  const save = s => { session = s; if (s) localStorage.setItem(SK, JSON.stringify(s)); else localStorage.removeItem(SK); };

  async function authCall(path, body) {
    let r;
    try {
      r = await fetch(URL_ + '/auth/v1/' + path, { method: 'POST', cache: 'no-store',
        headers: { apikey: KEY, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
    } catch (e) { throw new SbError(e.message, 0); }
    const j = await r.json().catch(() => ({}));
    if (!r.ok) throw new SbError(j.error_description || j.msg || j.message || j.error || r.statusText, r.status);
    return j;
  }
  const keep = j => save({ access_token: j.access_token, refresh_token: j.refresh_token,
    expires_at: j.expires_at || (Math.floor(Date.now() / 1000) + (j.expires_in || 3600)), user: { id: j.user && j.user.id } });

  let refreshing = null;
  async function token() {
    if (!session) throw new SbError('JWT missing', 401);
    if (session.expires_at - 60 > Date.now() / 1000) return session.access_token;
    if (!refreshing) refreshing = authCall('token?grant_type=refresh_token', { refresh_token: session.refresh_token })
      .then(keep).catch(e => { if (!e.network) save(null); throw e; }).finally(() => { refreshing = null; });
    await refreshing;
    return session.access_token;
  }

  async function req(method, path, body, extra) {
    const t = await token();
    let r;
    try {
      r = await fetch(URL_ + '/rest/v1/' + path, { method, cache: 'no-store',
        headers: Object.assign({ apikey: KEY, Authorization: 'Bearer ' + t, 'Content-Type': 'application/json',
          'Accept-Profile': 'app', 'Content-Profile': 'app' }, extra || {}),
        body: body === undefined ? undefined : JSON.stringify(body) });
    } catch (e) { throw new SbError(e.message, 0); }
    const txt = await r.text();
    let j = null; try { j = txt ? JSON.parse(txt) : null; } catch (e) { j = txt; }
    if (!r.ok) {
      if (r.status === 401) save(null);
      throw new SbError(j && (j.message || j.msg) || r.statusText, r.status);
    }
    return j;
  }

  const SB = {
    get session() { return session; },
    get userId() { return session && session.user && session.user.id; },
    friendly, SbError,
    async login(username, password) {
      username = String(username || '').trim().toLowerCase();
      const email = username.includes('@') ? username : username + '@' + DOMAIN;
      keep(await authCall('token?grant_type=password', { email, password }));
    },
    async logout() {
      try { if (session) await fetch(URL_ + '/auth/v1/logout', { method: 'POST', headers: { apikey: KEY, Authorization: 'Bearer ' + session.access_token } }); } catch (e) {}
      save(null);
    },
    async setPassword(password) {
      const t = await token();
      let r;
      try { r = await fetch(URL_ + '/auth/v1/user', { method: 'PUT', headers: { apikey: KEY, Authorization: 'Bearer ' + t, 'Content-Type': 'application/json' }, body: JSON.stringify({ password }) }); }
      catch (e) { throw new SbError(e.message, 0); }
      if (!r.ok) { const j = await r.json().catch(() => ({})); throw new SbError(j.msg || j.message || r.statusText, r.status); }
    },
    rpc: (fn, args) => req('POST', 'rpc/' + fn, args || {}),
    select: (table, query) => req('GET', table + (query ? '?' + query : '')),
    update: (table, query, body) => req('PATCH', table + '?' + query, body, { Prefer: 'return=representation' }),
    async fn(name, body) {          // دوال Edge (حسابات الموظفين)
      const headers = { apikey: KEY, 'Content-Type': 'application/json' };
      if (session) headers.Authorization = 'Bearer ' + await token();
      let r;
      try { r = await fetch(URL_ + '/functions/v1/' + name, { method: 'POST', headers, body: JSON.stringify(body) }); }
      catch (e) { throw new SbError(e.message, 0); }
      const j = await r.json().catch(() => ({}));
      if (!r.ok) throw new SbError(j.error || r.statusText, r.status);
      return j;
    },
    // للصفحات الداخلية: لازم تسجيل دخول
    requireLogin() {
      if (!session) { location.replace('/?next=' + encodeURIComponent(location.pathname.replace(/^\//, ''))); throw new Error('login'); }
    },
    uuid: () => (crypto.randomUUID ? crypto.randomUUID() : 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, c => {
      const r = crypto.getRandomValues(new Uint8Array(1))[0] & 15; return (c === 'x' ? r : (r & 3 | 8)).toString(16); })),
  };
  window.SB = SB;
})();
