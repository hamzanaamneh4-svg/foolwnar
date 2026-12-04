// حسابات الموظفين — دالة Edge على Supabase.
// إنشاء الحساب يحتاج مفتاح الخدمة (service role)، فما بصير من المتصفح.
// هاي الدالة تتحقق من صلاحية الطالب أولاً عبر قاعدة البيانات، وتعيين الدور يتم
// بجلسة الطالب نفسه، فقاعدة "ما حدا بيعطي صلاحية ما عنده" تبقى مطبّقة.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const URL_ = Deno.env.get("SUPABASE_URL")!;
const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY")!;
const SETUP_HASH = Deno.env.get("SETUP_CODE_SHA256") ?? "";
const ORIGINS = ["https://app.foolwnar.com"];
const DOMAIN = "staff.foolwnar.com";

const admin = createClient(URL_, SERVICE, { auth: { persistSession: false }, db: { schema: "app" } });

function cors(req: Request) {
  const o = req.headers.get("origin") ?? "";
  return {
    "Access-Control-Allow-Origin": ORIGINS.includes(o) ? o : ORIGINS[0],
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
}
const json = (req: Request, body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors(req), "Content-Type": "application/json" } });

const USER_RE = /^[a-z0-9_.]{3,30}$/;
const okPassword = (p: unknown) => typeof p === "string" && p.length >= 8 && p.length <= 72;
const okName = (n: unknown) => typeof n === "string" && n.trim().length >= 1 && n.trim().length <= 80;

async function sha256(s: string) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
function same(a: string, b: string) {
  if (a.length !== b.length) return false;
  let r = 0; for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}
async function ownerCount() {
  const { data: role } = await admin.from("roles").select("id").eq("key", "owner").single();
  const { count } = await admin.from("user_roles").select("id", { count: "exact", head: true })
    .eq("role_id", role!.id).is("location_id", null);
  return { ownerRole: role!.id as string, count: count ?? 0 };
}
async function createAuthUser(username: string, password: string, full_name: string) {
  const { data, error } = await admin.auth.admin.createUser({
    email: `${username}@${DOMAIN}`, password, email_confirm: true, user_metadata: { username, full_name },
  });
  if (error) throw new Error(error.message.includes("already") ? "USERNAME_TAKEN" : "CREATE_FAILED");
  const id = data.user.id;
  const { error: pe } = await admin.from("profiles").insert({ id, full_name: full_name.trim(), username });
  if (pe) { await admin.auth.admin.deleteUser(id); throw new Error(pe.code === "23505" ? "USERNAME_TAKEN" : "PROFILE_FAILED"); }
  return id;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors(req) });
  if (req.method !== "POST") return json(req, { error: "METHOD" }, 405);
  let b: Record<string, unknown>;
  try { b = await req.json(); } catch { return json(req, { error: "BAD_JSON" }, 400); }

  try {
    // ---------- تجهيز أول مالك (مرة وحدة، بكود إعداد) ----------
    if (b.action === "bootstrap") {
      const { ownerRole, count } = await ownerCount();
      if (count > 0 || !SETUP_HASH) return json(req, { error: "SETUP_CLOSED" }, 403);
      if (typeof b.code !== "string" || !same(await sha256(b.code.trim()), SETUP_HASH)) {
        await new Promise((r) => setTimeout(r, 1500));
        return json(req, { error: "BAD_CODE" }, 403);
      }
      const username = String(b.username ?? "").toLowerCase().trim();
      if (!USER_RE.test(username) || !okPassword(b.password) || !okName(b.full_name)) return json(req, { error: "BAD_INPUT" }, 400);
      const id = await createAuthUser(username, b.password as string, b.full_name as string);
      const { error } = await admin.from("user_roles").insert({ user_id: id, role_id: ownerRole, location_id: null });
      if (error) { await admin.auth.admin.deleteUser(id); return json(req, { error: "ROLE_FAILED" }, 500); }
      return json(req, { ok: true });
    }

    // ---------- باقي العمليات: لازم المستخدم مسجّل وعنده صلاحية ----------
    const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
    const { data: who } = await admin.auth.getUser(token);
    if (!who?.user) return json(req, { error: "UNAUTHENTICATED" }, 401);
    const me = createClient(URL_, ANON, {
      auth: { persistSession: false }, db: { schema: "app" },
      global: { headers: { Authorization: `Bearer ${token}` } },
    });
    const can = async (perm: string) => (await me.rpc("has_perm", { perm, loc: null })).data === true;
    if (!(await can("admin.users.manage"))) return json(req, { error: "FORBIDDEN" }, 403);

    if (b.action === "create") {
      const username = String(b.username ?? "").toLowerCase().trim();
      if (!USER_RE.test(username) || !okPassword(b.password) || !okName(b.full_name)) return json(req, { error: "BAD_INPUT" }, 400);
      const id = await createAuthUser(username, b.password as string, b.full_name as string);
      if (b.role_id) {
        const { error } = await me.rpc("admin_assign_role", { p_user: id, p_role: b.role_id, p_loc: b.location_id || null });
        if (error) { await admin.auth.admin.deleteUser(id); return json(req, { error: error.message }, 403); }
      }
      return json(req, { ok: true, id });
    }

    if (b.action === "set_password") {
      if (typeof b.user_id !== "string" || !okPassword(b.password)) return json(req, { error: "BAD_INPUT" }, 400);
      const { ownerRole } = await ownerCount();
      const { count } = await admin.from("user_roles").select("id", { count: "exact", head: true })
        .eq("user_id", b.user_id).eq("role_id", ownerRole);
      if ((count ?? 0) > 0 && b.user_id !== who.user.id && !(await can("admin.owner"))) return json(req, { error: "OWNER_ONLY" }, 403);
      const { error } = await admin.auth.admin.updateUserById(b.user_id, { password: b.password as string });
      if (error) return json(req, { error: "UPDATE_FAILED" }, 500);
      // تسجيل العملية بسجل التدقيق (بدون كلمة السر)
      await admin.from("audit_log").insert({ actor: who.user.id, action: "PASSWORD_RESET", table_name: "auth.users", row_id: b.user_id }).then(() => {}, () => {});
      return json(req, { ok: true });
    }

    return json(req, { error: "UNKNOWN_ACTION" }, 400);
  } catch (e) {
    const m = e instanceof Error ? e.message : "ERROR";
    return json(req, { error: /^[A-Z_]+$/.test(m) ? m : "ERROR" }, 400);
  }
});
