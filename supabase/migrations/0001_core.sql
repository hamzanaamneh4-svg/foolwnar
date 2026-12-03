-- =====================================================================
-- فول ونار — النواة: المواقع، المستخدمون، الأدوار والصلاحيات، سجل التدقيق
-- الصلاحيات كلها بيانات (جداول) يتحكم فيها المالك من لوحة التحكم،
-- وليست مكتوبة في الكود.
-- =====================================================================

create extension if not exists pgcrypto;

create schema if not exists app;
revoke all on schema app from public;
grant usage on schema app to authenticated;

-- ---------- المواقع (مستودع / فروع / مشغل) ----------
create table app.locations (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique check (code ~ '^[a-z0-9_]{2,20}$'),
  name        text not null check (length(name) between 1 and 80),
  kind        text not null check (kind in ('warehouse','branch','kitchen')),
  sort        int  not null default 0,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

-- ---------- ملف المستخدم (مربوط بـ auth.users في Supabase) ----------
create table app.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  full_name   text not null check (length(full_name) between 1 and 80),
  username    text unique check (username ~ '^[a-z0-9_.]{3,30}$'),
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

-- ---------- الصلاحيات ----------
create table app.permissions (
  key         text primary key check (key ~ '^[a-z_]+\.[a-z_.]+$'),
  module      text not null,
  name_ar     text not null,
  sensitive   boolean not null default false     -- رواتب، أرقام وطنية...
);

create table app.roles (
  id          uuid primary key default gen_random_uuid(),
  key         text not null unique check (key ~ '^[a-z_]{2,30}$'),
  name_ar     text not null,
  is_system   boolean not null default false,     -- دور المالك لا يُحذف
  created_at  timestamptz not null default now()
);

create table app.role_permissions (
  role_id        uuid not null references app.roles(id) on delete cascade,
  permission_key text not null references app.permissions(key) on delete cascade,
  primary key (role_id, permission_key)
);

-- location_id = null  ⇒ الدور يسري على كل المواقع
create table app.user_roles (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references app.profiles(id) on delete cascade,
  role_id     uuid not null references app.roles(id) on delete cascade,
  location_id uuid references app.locations(id) on delete cascade,
  granted_by  uuid references app.profiles(id),
  granted_at  timestamptz not null default now()
);
create unique index user_roles_uniq
  on app.user_roles (user_id, role_id, coalesce(location_id, '00000000-0000-0000-0000-000000000000'::uuid));

-- ---------- دوال فحص الصلاحية (تُستعمل في RLS وفي الدوال) ----------
create or replace function app.uid() returns uuid
language sql stable as $$ select auth.uid() $$;

create or replace function app.is_active_user() returns boolean
language sql stable security definer set search_path = app, pg_temp as $$
  select exists (select 1 from app.profiles p where p.id = auth.uid() and p.active)
$$;

-- هل المستخدم الحالي يملك الصلاحية؟ (على موقع محدد، أو على أي موقع إذا loc = null)
create or replace function app.has_perm(perm text, loc uuid default null) returns boolean
language sql stable security definer set search_path = app, pg_temp as $$
  select app.is_active_user() and exists (
    select 1
    from app.user_roles ur
    join app.role_permissions rp on rp.role_id = ur.role_id
    where ur.user_id = auth.uid()
      and rp.permission_key = perm
      and (ur.location_id is null or loc is null or ur.location_id = loc)
  )
$$;

-- يرمي خطأ إذا ما في صلاحية (للاستعمال داخل الدوال)
create or replace function app.require_perm(perm text, loc uuid default null) returns void
language plpgsql stable security definer set search_path = app, pg_temp as $$
begin
  if not app.has_perm(perm, loc) then
    raise exception 'FORBIDDEN: %', perm using errcode = '42501';
  end if;
end $$;

-- ---------- سجل التدقيق (إضافة فقط) ----------
create table app.audit_log (
  id          bigint generated always as identity primary key,
  at          timestamptz not null default now(),
  actor       uuid,                       -- auth.uid() وقت العملية
  action      text not null,              -- INSERT / UPDATE / DELETE / أو اسم عملية
  table_name  text not null,
  row_id      text,
  old_data    jsonb,
  new_data    jsonb
);
create index audit_log_at_idx on app.audit_log (at desc);
create index audit_log_row_idx on app.audit_log (table_name, row_id);

-- حقول لا تُكتب نصاً في السجل (مشفرة أصلاً أو حساسة)
create or replace function app.audit_redact(j jsonb) returns jsonb
language sql immutable as $$
  select case when j is null then null else
    (select coalesce(jsonb_object_agg(k, case when k like '%\_enc' then to_jsonb('[encrypted]'::text) else v end), '{}'::jsonb)
     from jsonb_each(j) as e(k, v))
  end
$$;

create or replace function app.audit_trigger() returns trigger
language plpgsql security definer set search_path = app, pg_temp as $$
declare
  o jsonb := case when tg_op in ('UPDATE','DELETE') then app.audit_redact(to_jsonb(old)) end;
  n jsonb := case when tg_op in ('INSERT','UPDATE') then app.audit_redact(to_jsonb(new)) end;
begin
  insert into app.audit_log(actor, action, table_name, row_id, old_data, new_data)
  values (auth.uid(), tg_op, tg_table_name,
          coalesce(n->>'id', o->>'id', n->>'user_id', o->>'user_id'), o, n);
  return coalesce(new, old);
end $$;

-- منع تعديل/حذف سجل التدقيق حتى من المالك
create or replace function app.deny_change() returns trigger
language plpgsql as $$
begin
  raise exception 'APPEND_ONLY: % is append-only', tg_table_name using errcode = '42501';
end $$;

create trigger audit_log_no_update before update or delete on app.audit_log
  for each row execute function app.deny_change();

-- تدقيق جداول النواة
create trigger t_audit after insert or update or delete on app.locations        for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.profiles         for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.roles            for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.role_permissions for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.user_roles       for each row execute function app.audit_trigger();

-- ---------- حماية دور المالك: ما بصير يضل النظام بلا مالك ----------
create or replace function app.protect_owner() returns trigger
language plpgsql security definer set search_path = app, pg_temp as $$
declare owner_role uuid := (select id from app.roles where key = 'owner');
begin
  if tg_table_name = 'roles' then
    if old.is_system then raise exception 'SYSTEM_ROLE: لا يمكن حذف/تعديل دور نظامي'; end if;
    return coalesce(new, old);
  end if;
  if tg_table_name = 'role_permissions' then
    if old.role_id = owner_role then raise exception 'OWNER_PERMS: صلاحيات المالك ثابتة'; end if;
    return old;
  end if;
  -- user_roles
  if old.role_id = owner_role and old.location_id is null and
     (tg_op = 'DELETE' or new.role_id <> owner_role or new.location_id is not null) and
     (select count(*) from app.user_roles ur join app.profiles p on p.id = ur.user_id
       where ur.role_id = owner_role and ur.location_id is null and p.active) <= 1 then
    raise exception 'LAST_OWNER: لازم يضل مالك واحد على الأقل';
  end if;
  return coalesce(new, old);
end $$;

create trigger t_protect_owner before update or delete on app.roles            for each row execute function app.protect_owner();
create trigger t_protect_owner before delete           on app.role_permissions for each row execute function app.protect_owner();
create trigger t_protect_owner before update or delete on app.user_roles       for each row execute function app.protect_owner();
