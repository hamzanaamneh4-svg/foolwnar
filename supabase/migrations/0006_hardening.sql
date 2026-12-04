-- =====================================================================
-- تشديد بعد فحص Supabase Security Advisor:
-- الدوال المنشأة بعد 0004 أخذت صلاحية التنفيذ الافتراضية لـ PUBLIC (ومنها anon).
-- الدوال كانت ترفض الزائر داخلياً، لكن نسحب الصلاحية من الجذر ونمنع تكرارها.
-- =====================================================================
alter default privileges in schema app revoke execute on functions from public;
alter default privileges in schema app revoke execute on functions from anon;

revoke execute on all functions in schema app from public, anon;
-- دوال داخلية (تريغر/تحقق) لا تُستدعى من الواجهة
revoke execute on function app.check_balanced(), app.assert_balanced(uuid) from authenticated;

-- search_path ثابت لكل دوال app
alter function app.uid()              set search_path = app, pg_temp;
alter function app.touch_updated_at() set search_path = app, pg_temp;
alter function app.next_item_code()   set search_path = app, pg_temp;
alter function app.deny_change()      set search_path = app, pg_temp;
alter function app.audit_redact(jsonb) set search_path = app, pg_temp;
