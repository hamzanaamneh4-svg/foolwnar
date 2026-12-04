-- فول ونار — ملف النشر الكامل لـ Supabase (الهجرات + البيانات الأساسية). يُشغَّل مرة واحدة على قاعدة فارغة.
begin;

-- ===== supabase/migrations/0001_core.sql =====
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

-- ===== supabase/migrations/0002_inventory.sql =====
-- =====================================================================
-- المستودع: دمج نسختي Apps Script و Claude Artifact
--   من Apps Script: سندات مرقّمة، مورد + فاتورة + سعر، مرتجع، منع الصرف فوق الرصيد
--   من Artifact  : تعدد المواقع، التحويل بينها، الجرد لكل موقع
-- التصميم: سند (voucher) + بنود + دفتر حركات (ledger) للإضافة فقط.
-- الرصيد = مجموع ledger.delta. التصحيح بسند عكسي، لا بالتعديل أو الحذف.
-- =====================================================================

create table app.units (
  id    smallint generated always as identity primary key,
  name  text not null unique check (length(name) between 1 and 30)
);

create table app.categories (
  id    smallint generated always as identity primary key,
  name  text not null unique check (length(name) between 1 and 40)
);

create table app.suppliers (
  id         uuid primary key default gen_random_uuid(),
  name       text not null unique check (length(name) between 1 and 80),
  phone      text check (phone ~ '^[0-9+ ]{7,20}$'),
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table app.items (
  id                  uuid primary key default gen_random_uuid(),
  code                text not null unique check (code ~ '^I[0-9]{3,5}$'),
  name                text not null check (length(name) between 1 and 80),
  unit_id             smallint references app.units(id),
  category_id         smallint references app.categories(id),
  default_supplier_id uuid references app.suppliers(id),
  min_qty             numeric(12,3) not null default 0 check (min_qty >= 0),   -- لكل موقع
  last_cost           numeric(12,3) not null default 0 check (last_cost >= 0), -- سعر الوحدة بالدينار
  active              boolean not null default true,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
create unique index items_name_uniq on app.items (lower(btrim(name)));

create sequence app.item_code_seq start 1;
create or replace function app.next_item_code() returns text
language sql volatile as $$ select 'I' || lpad(nextval('app.item_code_seq')::text, 3, '0') $$;
alter table app.items alter column code set default app.next_item_code();

-- ---------- السندات ----------
-- receive          استلام من مورد      → to_location  (+)
-- transfer         تحويل/صرف لفرع      from → to       (− / +)
-- waste            تالف                from_location   (−)
-- supplier_return  مرتجع للمورد        from_location   (−)
-- count            جرد                 location: يثبّت الرصيد على المعدود
-- reversal         سند عكسي لتصحيح سند سابق
create table app.vouchers (
  id             uuid primary key default gen_random_uuid(),
  no             text not null unique,
  type           text not null check (type in ('receive','transfer','waste','supplier_return','count','reversal')),
  from_location  uuid references app.locations(id),
  to_location    uuid references app.locations(id),
  supplier_id    uuid references app.suppliers(id),
  invoice_no     text check (length(invoice_no) <= 40),
  note           text check (length(note) <= 500),
  occurred_at    timestamptz not null,               -- وقت الحركة (افتراضياً = وقت الخادم)
  created_at     timestamptz not null default now(), -- وقت الخادم الفعلي، لا يغيّره المستخدم
  created_by     uuid not null references app.profiles(id),
  reverses_id    uuid unique references app.vouchers(id),
  check (from_location is distinct from to_location)
);
create index vouchers_occurred_idx on app.vouchers (occurred_at desc);

create table app.voucher_lines (
  id          uuid primary key default gen_random_uuid(),
  voucher_id  uuid not null references app.vouchers(id),
  item_id     uuid not null references app.items(id),
  qty         numeric(12,3) not null check (qty >= 0),       -- في الجرد = الكمية المعدودة
  unit_cost   numeric(12,3) check (unit_cost >= 0),
  total       numeric(14,3) generated always as (round(qty * coalesce(unit_cost, 0), 3)) stored,
  count_diff  numeric(12,3)                                   -- فرق الجرد يُحفظ وقت الحفظ
);
create index voucher_lines_voucher_idx on app.voucher_lines (voucher_id);

create table app.ledger (
  id          bigint generated always as identity primary key,
  voucher_id  uuid not null references app.vouchers(id),
  line_id     uuid not null references app.voucher_lines(id),
  item_id     uuid not null references app.items(id),
  location_id uuid not null references app.locations(id),
  delta       numeric(12,3) not null,
  at          timestamptz not null
);
create index ledger_item_loc_idx on app.ledger (item_id, location_id, at);

-- إقفال الفترات: لا يُسجَّل شيء بتاريخ قبل آخر إقفال
create table app.period_locks (
  location_id uuid primary key references app.locations(id),
  locked_until timestamptz not null,
  locked_by    uuid references app.profiles(id),
  locked_at    timestamptz not null default now()
);

-- عدّادات أرقام السندات حسب البادئة
create table app.voucher_seq (prefix text primary key, last int not null default 0);

-- الدفاتر للإضافة فقط
create trigger t_append_only before update or delete on app.vouchers      for each row execute function app.deny_change();
create trigger t_append_only before update or delete on app.voucher_lines for each row execute function app.deny_change();
create trigger t_append_only before update or delete on app.ledger        for each row execute function app.deny_change();

create trigger t_audit after insert or update or delete on app.items        for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.suppliers    for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.period_locks for each row execute function app.audit_trigger();
create trigger t_audit after insert on app.vouchers for each row execute function app.audit_trigger();

create or replace function app.touch_updated_at() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;
create trigger t_touch before update on app.items for each row execute function app.touch_updated_at();

-- ---------- الأرصدة ----------
create view app.stock_balances with (security_invoker = true) as
  select item_id, location_id, sum(delta)::numeric(12,3) as qty
  from app.ledger group by item_id, location_id;

create or replace function app.balance_of(p_item uuid, p_loc uuid) returns numeric
language sql stable security definer set search_path = app, pg_temp as $$
  select coalesce(sum(delta), 0) from app.ledger where item_id = p_item and location_id = p_loc
$$;

create or replace function app.next_voucher_no(p_prefix text) returns text
language plpgsql security definer set search_path = app, pg_temp as $$
declare n int;
begin
  insert into app.voucher_seq(prefix, last) values (p_prefix, 1)
  on conflict (prefix) do update set last = app.voucher_seq.last + 1
  returning last into n;
  return p_prefix || '-' || lpad(n::text, 4, '0');
end $$;

-- =====================================================================
-- نقطة الكتابة الوحيدة على المخزون. الواجهة لا تكتب في الجداول مباشرة.
-- p = {type, from, to, location, supplier_id, invoice_no, note, occurred_at,
--      lines:[{item_id, qty, unit_cost}]}   (from/to/location = id للموقع)
-- =====================================================================
create or replace function app.post_voucher(p jsonb) returns jsonb
language plpgsql security definer set search_path = app, pg_temp as $$
declare
  v_type   text := p->>'type';
  v_from   uuid := nullif(p->>'from','')::uuid;
  v_to     uuid := nullif(p->>'to','')::uuid;
  v_at     timestamptz := now();
  v_id     uuid;
  v_no     text;
  v_prefix text;
  v_line   jsonb;
  v_item   app.items%rowtype;
  v_qty    numeric;
  v_cost   numeric;
  v_line_id uuid;
  v_bal    numeric;
  v_diff   numeric;
  v_kind_to text;
  v_count  int := 0;
  v_lock   timestamptz;
begin
  if not app.is_active_user() then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if jsonb_typeof(p->'lines') <> 'array' or jsonb_array_length(p->'lines') = 0 then
    raise exception 'BAD_INPUT: lines required';
  end if;
  if jsonb_array_length(p->'lines') > 200 then raise exception 'BAD_INPUT: too many lines'; end if;

  if v_type = 'count' then v_from := nullif(p->>'location','')::uuid; v_to := null; end if;

  -- التحقق من نوع السند والمواقع والصلاحيات
  case v_type
    when 'receive' then
      if v_to is null or v_from is not null then raise exception 'BAD_INPUT: receive needs to'; end if;
      perform app.require_perm('inventory.receive', v_to);
      v_prefix := 'س';
    when 'transfer' then
      if v_to is null or v_from is null then raise exception 'BAD_INPUT: transfer needs from/to'; end if;
      perform app.require_perm('inventory.transfer', v_from);
      select kind into v_kind_to from app.locations where id = v_to;
      v_prefix := case when v_kind_to = 'warehouse' then 'ر' else 'ص' end;  -- مرتجع من فرع للمستودع / صرف
    when 'waste' then
      if v_from is null or v_to is not null then raise exception 'BAD_INPUT: waste needs from'; end if;
      perform app.require_perm('inventory.waste', v_from);
      v_prefix := 'ت';
    when 'supplier_return' then
      if v_from is null or v_to is not null then raise exception 'BAD_INPUT: supplier_return needs from'; end if;
      perform app.require_perm('inventory.receive', v_from);
      v_prefix := 'م';
    when 'count' then
      if v_from is null then raise exception 'BAD_INPUT: count needs location'; end if;
      perform app.require_perm('inventory.count', v_from);
      v_prefix := 'ج';
    else
      raise exception 'BAD_INPUT: unknown type %', v_type;
  end case;

  if exists (select 1 from app.locations where id in (v_from, v_to) and not active) or
     (v_from is not null and not exists (select 1 from app.locations where id = v_from)) or
     (v_to   is not null and not exists (select 1 from app.locations where id = v_to)) then
    raise exception 'BAD_INPUT: unknown or inactive location';
  end if;

  -- وقت بأثر رجعي بس بصلاحية خاصة، ومش قبل الإقفال، ومش بالمستقبل
  if p ? 'occurred_at' and p->>'occurred_at' is not null then
    v_at := (p->>'occurred_at')::timestamptz;
    if v_at > now() + interval '5 minutes' then raise exception 'BAD_INPUT: future date'; end if;
    if v_at < now() - interval '10 minutes' then
      perform app.require_perm('inventory.backdate', coalesce(v_from, v_to));
    end if;
  end if;
  select max(locked_until) into v_lock from app.period_locks where location_id in (v_from, v_to);
  if v_lock is not null and v_at <= v_lock then raise exception 'PERIOD_LOCKED: %', v_lock; end if;

  if p->>'supplier_id' is not null and not exists (select 1 from app.suppliers where id = (p->>'supplier_id')::uuid and active) then
    raise exception 'BAD_INPUT: unknown supplier';
  end if;

  v_no := app.next_voucher_no(v_prefix);
  insert into app.vouchers(no, type, from_location, to_location, supplier_id, invoice_no, note, occurred_at, created_by)
  values (v_no, v_type,
          case when v_type = 'receive' then null else v_from end,
          v_to,
          nullif(p->>'supplier_id','')::uuid,
          nullif(btrim(p->>'invoice_no'),''),
          nullif(btrim(p->>'note'),''),
          v_at, auth.uid())
  returning id into v_id;

  for v_line in select * from jsonb_array_elements(p->'lines') loop
    select * into v_item from app.items where id = (v_line->>'item_id')::uuid;
    if not found or not v_item.active then raise exception 'BAD_INPUT: unknown or inactive item'; end if;
    v_qty  := (v_line->>'qty')::numeric;
    v_cost := nullif(v_line->>'unit_cost','')::numeric;
    if v_qty is null or v_qty < 0 or v_qty > 100000 or (v_type <> 'count' and v_qty = 0) then
      raise exception 'BAD_INPUT: qty';
    end if;
    if v_cost is not null and (v_cost < 0 or v_cost > 100000) then raise exception 'BAD_INPUT: unit_cost'; end if;
    if v_cost is null then v_cost := v_item.last_cost; end if;

    -- قفل على الصنف لمنع سباق الأرصدة
    perform pg_advisory_xact_lock(hashtext(v_item.id::text));

    if v_type = 'count' then
      v_bal  := app.balance_of(v_item.id, v_from);
      v_diff := v_qty - v_bal;
      insert into app.voucher_lines(voucher_id, item_id, qty, unit_cost, count_diff)
        values (v_id, v_item.id, v_qty, v_cost, v_diff) returning id into v_line_id;
      if v_diff <> 0 then
        insert into app.ledger(voucher_id, line_id, item_id, location_id, delta, at)
          values (v_id, v_line_id, v_item.id, v_from, v_diff, v_at);
      end if;
    else
      if v_type in ('transfer','waste','supplier_return') then
        v_bal := app.balance_of(v_item.id, v_from);
        if v_bal - v_qty < 0 and not app.has_perm('inventory.allow_negative', v_from) then
          raise exception 'INSUFFICIENT_STOCK: % (الرصيد %)', v_item.name, v_bal;
        end if;
      end if;
      insert into app.voucher_lines(voucher_id, item_id, qty, unit_cost)
        values (v_id, v_item.id, v_qty, v_cost) returning id into v_line_id;
      if v_type in ('transfer','waste','supplier_return') then
        insert into app.ledger(voucher_id, line_id, item_id, location_id, delta, at)
          values (v_id, v_line_id, v_item.id, v_from, -v_qty, v_at);
      end if;
      if v_type in ('receive','transfer') then
        insert into app.ledger(voucher_id, line_id, item_id, location_id, delta, at)
          values (v_id, v_line_id, v_item.id, v_to, v_qty, v_at);
      end if;
      if v_type = 'receive' and (v_line->>'unit_cost') is not null then
        update app.items set last_cost = v_cost where id = v_item.id;
      end if;
    end if;
    v_count := v_count + 1;
  end loop;

  return jsonb_build_object('id', v_id, 'no', v_no, 'lines', v_count);
end $$;

-- سند عكسي: يلغي أثر سند سابق بالكامل (للمخوّلين فقط)
create or replace function app.reverse_voucher(p_voucher uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = app, pg_temp as $$
declare v app.vouchers%rowtype; v_id uuid; v_no text; r record; v_line uuid;
begin
  select * into v from app.vouchers where id = p_voucher;
  if not found then raise exception 'NOT_FOUND'; end if;
  perform app.require_perm('inventory.reverse', coalesce(v.from_location, v.to_location));
  if v.type = 'reversal' then raise exception 'BAD_INPUT: cannot reverse a reversal'; end if;
  if exists (select 1 from app.vouchers where reverses_id = p_voucher) then raise exception 'ALREADY_REVERSED'; end if;
  if coalesce(btrim(p_reason),'') = '' then raise exception 'BAD_INPUT: reason required'; end if;

  v_no := app.next_voucher_no('ع');
  insert into app.vouchers(no, type, from_location, to_location, note, occurred_at, created_by, reverses_id)
  values (v_no, 'reversal', v.from_location, v.to_location, left(p_reason, 500), now(), auth.uid(), v.id)
  returning id into v_id;

  for r in select l.*, vl.qty, vl.unit_cost from app.ledger l join app.voucher_lines vl on vl.id = l.line_id
           where l.voucher_id = p_voucher loop
    insert into app.voucher_lines(voucher_id, item_id, qty, unit_cost) values (v_id, r.item_id, abs(r.delta), r.unit_cost)
      returning id into v_line;
    insert into app.ledger(voucher_id, line_id, item_id, location_id, delta, at)
      values (v_id, v_line, r.item_id, r.location_id, -r.delta, now());
  end loop;
  return jsonb_build_object('id', v_id, 'no', v_no);
end $$;

create or replace function app.lock_period(p_loc uuid, p_until timestamptz) returns void
language plpgsql security definer set search_path = app, pg_temp as $$
begin
  perform app.require_perm('inventory.lock_period', p_loc);
  if p_until > now() then raise exception 'BAD_INPUT: future'; end if;
  insert into app.period_locks(location_id, locked_until, locked_by) values (p_loc, p_until, auth.uid())
  on conflict (location_id) do update
    set locked_until = greatest(app.period_locks.locked_until, excluded.locked_until),
        locked_by = excluded.locked_by, locked_at = now();
end $$;

-- ===== supabase/migrations/0003_hr.sql =====
-- =====================================================================
-- شؤون الموظفين: الموظفون، المتقدمون (Linktree)، السجل
-- الحقول الحساسة مشفرة داخل القاعدة (AES عبر pgcrypto) بمفتاح في Supabase Vault.
-- لا قراءة ولا كتابة مباشرة: كل شيء عبر دوال تفحص الصلاحية وتفك التشفير
-- فقط للحقول المسموحة للمستخدم.
-- =====================================================================

-- المفتاح من Vault (لا يُخزَّن في الكود ولا في الجداول)
create or replace function app.pii_key() returns text
language plpgsql stable security definer set search_path = app, pg_temp as $$
declare k text;
begin
  select decrypted_secret into k from vault.decrypted_secrets where name = 'pii_key';
  if k is null or length(k) < 32 then raise exception 'PII_KEY_MISSING'; end if;
  return k;
end $$;
revoke all on function app.pii_key() from public;

create or replace function app.enc(t text) returns bytea
language sql volatile security definer set search_path = app, extensions, public, pg_temp as $$
  select case when t is null or t = '' then null
              else pgp_sym_encrypt(t, app.pii_key(), 'cipher-algo=aes256') end
$$;
create or replace function app.dec(b bytea) returns text
language sql stable security definer set search_path = app, extensions, public, pg_temp as $$
  select case when b is null then null else pgp_sym_decrypt(b, app.pii_key()) end
$$;
-- بصمة للبحث/منع التكرار بدون كشف القيمة (HMAC)
create or replace function app.blind(t text) returns text
language sql stable security definer set search_path = app, extensions, public, pg_temp as $$
  select case when t is null or t = '' then null
              else encode(hmac(regexp_replace(t, '\D', '', 'g'), app.pii_key(), 'sha256'), 'hex') end
$$;
revoke all on function app.enc(text), app.dec(bytea), app.blind(text) from public;

create table app.hr_sections (
  id    smallint generated always as identity primary key,
  name  text not null unique
);

create table app.employees (
  id               uuid primary key default gen_random_uuid(),
  full_name        text not null check (length(full_name) between 1 and 80),
  location_id      uuid references app.locations(id),
  section_id       smallint references app.hr_sections(id),
  status           text not null default 'probation' check (status in ('probation','confirmed','suspended','resigned')),
  start_date       date,
  shift            text check (length(shift) <= 60),
  uniform          text check (length(uniform) <= 60),
  notes            text check (length(notes) <= 2000),
  docs             jsonb not null default '{}'::jsonb,
  -- مشفّر
  phone_enc        bytea,
  phone_blind      text,
  national_id_enc  bytea,
  address_enc      bytea,
  emergency_enc    bytea,
  salary_enc       bytea,
  profile_id       uuid references app.profiles(id),     -- إذا الموظف عنده حساب بالنظام
  legacy_id        text unique,                            -- المعرّف من النظام القديم
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

create table app.applicants (
  id               uuid primary key default gen_random_uuid(),
  source           text not null default 'manual' check (source in ('linktree','manual','website')),
  full_name        text not null check (length(full_name) between 1 and 80),
  phone_enc        bytea,
  phone_blind      text,
  email_enc        bytea,
  birth_date       date,
  nationality      text, area text, education text, experience text, last_job text,
  expected_salary  text, job text,
  stage            text not null default 'new' check (stage in ('new','interview','trial','accepted','reserve','rejected')),
  scores           jsonb not null default '{}'::jsonb,
  hidden           boolean not null default false,
  employee_id      uuid references app.employees(id),
  location_id      uuid references app.locations(id),
  notes            text check (length(notes) <= 2000),
  applied_at       timestamptz,
  purge_after      date,          -- سياسة الاحتفاظ (قانون حماية البيانات)
  legacy_id        text unique,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create unique index applicants_phone_blind_uniq on app.applicants (phone_blind) where source = 'linktree';

create table app.hr_records (
  id          uuid primary key default gen_random_uuid(),
  employee_id uuid not null references app.employees(id),
  type        text not null check (type in ('absence','late','leave','sick','advance','deduction','bonus','warning','evaluation')),
  date        date not null,
  amount      numeric(10,3) check (amount >= 0),
  minutes     int check (minutes between 0 and 1440),
  level       text,
  scores      jsonb,
  note        text check (length(note) <= 1000),
  voided      boolean not null default false,   -- حذف ناعم
  created_by  uuid references app.profiles(id),
  created_at  timestamptz not null default now(),
  check ((type in ('advance','deduction','bonus')) = (amount is not null))
);
create index hr_records_emp_date on app.hr_records (employee_id, date);

create trigger t_audit after insert or update or delete on app.employees  for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.applicants for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.hr_records for each row execute function app.audit_trigger();
create trigger t_touch before update on app.employees  for each row execute function app.touch_updated_at();
create trigger t_touch before update on app.applicants for each row execute function app.touch_updated_at();
create trigger t_no_delete before delete on app.hr_records for each row execute function app.deny_change();

-- ---------- قراءة الموظفين: كل حقل حساس حسب صلاحيته ----------
create or replace function app.hr_list_employees() returns table (
  id uuid, full_name text, location_id uuid, section_id smallint, status text, start_date date,
  shift text, uniform text, notes text, docs jsonb,
  phone text, national_id text, address text, emergency text, salary numeric
)
language plpgsql stable security definer set search_path = app, pg_temp as $$
declare
  can_pii    boolean := app.has_perm('hr.pii.view');
  can_salary boolean := app.has_perm('hr.salary.view');
  can_all    boolean := app.has_perm('hr.employees.view', null) and exists (
                 select 1 from app.user_roles ur join app.role_permissions rp on rp.role_id = ur.role_id
                 where ur.user_id = auth.uid() and rp.permission_key = 'hr.employees.view' and ur.location_id is null);
begin
  if not app.has_perm('hr.employees.view') then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  return query
    select e.id, e.full_name, e.location_id, e.section_id, e.status, e.start_date,
           e.shift, e.uniform, e.notes, e.docs,
           case when can_pii then app.dec(e.phone_enc) end,
           case when can_pii then app.dec(e.national_id_enc) end,
           case when can_pii then app.dec(e.address_enc) end,
           case when can_pii then app.dec(e.emergency_enc) end,
           case when can_salary then app.dec(e.salary_enc)::numeric end
    from app.employees e
    where can_all or app.has_perm('hr.employees.view', e.location_id);
end $$;

-- ---------- حفظ موظف (إضافة/تعديل) ----------
create or replace function app.hr_save_employee(p jsonb) returns uuid
language plpgsql security definer set search_path = app, pg_temp as $$
declare v_id uuid := nullif(p->>'id','')::uuid; v_loc uuid := nullif(p->>'location_id','')::uuid;
begin
  perform app.require_perm('hr.employees.edit', v_loc);
  if (p ? 'salary') then perform app.require_perm('hr.salary.edit'); end if;
  if (p ? 'national_id' or p ? 'phone' or p ? 'address' or p ? 'emergency') then perform app.require_perm('hr.pii.edit'); end if;
  if (p->>'salary') is not null and ((p->>'salary')::numeric < 0 or (p->>'salary')::numeric > 100000) then
    raise exception 'BAD_INPUT: salary';
  end if;

  if v_id is null then
    insert into app.employees(full_name, location_id, section_id, status, start_date, shift, uniform, notes, docs,
                              phone_enc, phone_blind, national_id_enc, address_enc, emergency_enc, salary_enc)
    values (btrim(p->>'full_name'), v_loc, nullif(p->>'section_id','')::smallint,
            coalesce(p->>'status','probation'), nullif(p->>'start_date','')::date,
            p->>'shift', p->>'uniform', p->>'notes', coalesce(p->'docs','{}'::jsonb),
            app.enc(p->>'phone'), app.blind(p->>'phone'), app.enc(p->>'national_id'),
            app.enc(p->>'address'), app.enc(p->>'emergency'), app.enc(p->>'salary'))
    returning id into v_id;
  else
    -- تعديل موظف بموقع آخر يحتاج صلاحية على موقعه الحالي أيضاً
    perform app.require_perm('hr.employees.edit', (select location_id from app.employees where id = v_id));
    update app.employees set
      full_name   = coalesce(btrim(p->>'full_name'), full_name),
      location_id = case when p ? 'location_id' then v_loc else location_id end,
      section_id  = case when p ? 'section_id' then nullif(p->>'section_id','')::smallint else section_id end,
      status      = coalesce(p->>'status', status),
      start_date  = case when p ? 'start_date' then nullif(p->>'start_date','')::date else start_date end,
      shift       = case when p ? 'shift' then p->>'shift' else shift end,
      uniform     = case when p ? 'uniform' then p->>'uniform' else uniform end,
      notes       = case when p ? 'notes' then p->>'notes' else notes end,
      docs        = coalesce(p->'docs', docs),
      phone_enc   = case when p ? 'phone' then app.enc(p->>'phone') else phone_enc end,
      phone_blind = case when p ? 'phone' then app.blind(p->>'phone') else phone_blind end,
      national_id_enc = case when p ? 'national_id' then app.enc(p->>'national_id') else national_id_enc end,
      address_enc = case when p ? 'address' then app.enc(p->>'address') else address_enc end,
      emergency_enc = case when p ? 'emergency' then app.enc(p->>'emergency') else emergency_enc end,
      salary_enc  = case when p ? 'salary' then app.enc(p->>'salary') else salary_enc end
    where id = v_id;
    if not found then raise exception 'NOT_FOUND'; end if;
  end if;
  return v_id;
end $$;

-- ---------- تقرير الرواتب الشهري (كان على الواجهة، صار على الخادم) ----------
create or replace function app.hr_month_report(p_month date) returns table (
  employee_id uuid, full_name text, salary numeric, advances numeric, deductions numeric,
  bonuses numeric, net numeric, absences int, lates int, warnings int, avg_eval numeric
)
language plpgsql stable security definer set search_path = app, pg_temp as $$
declare m0 date := date_trunc('month', p_month)::date; m1 date := (date_trunc('month', p_month) + interval '1 month')::date;
begin
  perform app.require_perm('hr.salary.view');
  return query
    select e.id, e.full_name, s.salary,
      coalesce(sum(r.amount) filter (where r.type = 'advance'), 0),
      coalesce(sum(r.amount) filter (where r.type = 'deduction'), 0),
      coalesce(sum(r.amount) filter (where r.type = 'bonus'), 0),
      coalesce(s.salary,0) - coalesce(sum(r.amount) filter (where r.type in ('advance','deduction')), 0)
                           + coalesce(sum(r.amount) filter (where r.type = 'bonus'), 0),
      (count(*) filter (where r.type = 'absence'))::int,
      (count(*) filter (where r.type = 'late'))::int,
      (count(*) filter (where r.type = 'warning'))::int,
      round(avg((select avg(v::numeric) from jsonb_each_text(r.scores) as x(k, v))) filter (where r.type = 'evaluation'), 2)
    from app.employees e
    cross join lateral (select app.dec(e.salary_enc)::numeric as salary) s
    left join app.hr_records r on r.employee_id = e.id and not r.voided and r.date >= m0 and r.date < m1
    where e.status <> 'resigned'
    group by e.id, e.full_name, s.salary
    order by e.full_name;
end $$;

-- ===== supabase/migrations/0004_admin_and_rls.sql =====
-- =====================================================================
-- إدارة الصلاحيات من لوحة التحكم + RLS + منح الصلاحيات على مستوى القاعدة
-- مبدأ: لا أحد يمنح صلاحية لا يملكها (منع تصعيد الصلاحيات)،
--       ودور المالك لا يمنحه إلا مالك.
-- =====================================================================

create or replace function app.admin_create_role(p_key text, p_name text) returns uuid
language plpgsql security definer set search_path = app, pg_temp as $$
declare v uuid;
begin
  perform app.require_perm('admin.roles.manage');
  insert into app.roles(key, name_ar) values (p_key, p_name) returning id into v;
  return v;
end $$;

create or replace function app.admin_set_role_permission(p_role uuid, p_perm text, p_on boolean) returns void
language plpgsql security definer set search_path = app, pg_temp as $$
begin
  perform app.require_perm('admin.roles.manage');
  if (select is_system from app.roles where id = p_role) then raise exception 'SYSTEM_ROLE'; end if;
  if not app.has_perm(p_perm) then raise exception 'NO_ESCALATION: لا يمكنك منح صلاحية لا تملكها'; end if;
  if p_on then
    insert into app.role_permissions(role_id, permission_key) values (p_role, p_perm) on conflict do nothing;
  else
    delete from app.role_permissions where role_id = p_role and permission_key = p_perm;
  end if;
end $$;

create or replace function app.admin_assign_role(p_user uuid, p_role uuid, p_loc uuid default null) returns void
language plpgsql security definer set search_path = app, pg_temp as $$
declare missing text;
begin
  perform app.require_perm('admin.users.manage');
  if (select key from app.roles where id = p_role) = 'owner' and not app.has_perm('admin.owner') then
    raise exception 'OWNER_ONLY';
  end if;
  -- كل صلاحيات الدور لازم تكون عند المانح
  select string_agg(rp.permission_key, ', ') into missing
  from app.role_permissions rp where rp.role_id = p_role and not app.has_perm(rp.permission_key, p_loc);
  if missing is not null then raise exception 'NO_ESCALATION: %', missing; end if;
  insert into app.user_roles(user_id, role_id, location_id, granted_by) values (p_user, p_role, p_loc, auth.uid())
  on conflict do nothing;
end $$;

create or replace function app.admin_revoke_role(p_user_role uuid) returns void
language plpgsql security definer set search_path = app, pg_temp as $$
begin
  perform app.require_perm('admin.users.manage');
  if (select r.key from app.user_roles ur join app.roles r on r.id = ur.role_id where ur.id = p_user_role) = 'owner'
     and not app.has_perm('admin.owner') then raise exception 'OWNER_ONLY'; end if;
  delete from app.user_roles where id = p_user_role;
end $$;

create or replace function app.admin_set_user_active(p_user uuid, p_active boolean) returns void
language plpgsql security definer set search_path = app, pg_temp as $$
begin
  perform app.require_perm('admin.users.manage');
  if p_user = auth.uid() then raise exception 'BAD_INPUT: cannot change yourself'; end if;
  if exists (select 1 from app.user_roles ur join app.roles r on r.id = ur.role_id where ur.user_id = p_user and r.key = 'owner')
     and not app.has_perm('admin.owner') then raise exception 'OWNER_ONLY'; end if;
  update app.profiles set active = p_active where id = p_user;
end $$;

-- صلاحياتي (للواجهة: تخفي/تظهر الشاشات — الحماية الحقيقية بالقاعدة)
create or replace function app.my_permissions() returns table (permission_key text, location_id uuid)
language sql stable security definer set search_path = app, pg_temp as $$
  select distinct rp.permission_key, ur.location_id
  from app.user_roles ur join app.role_permissions rp on rp.role_id = ur.role_id
  where ur.user_id = auth.uid() and app.is_active_user()
$$;

create or replace function app.hr_void_record(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = app, pg_temp as $$
begin
  perform app.require_perm('hr.records.edit',
    (select e.location_id from app.hr_records r join app.employees e on e.id = r.employee_id where r.id = p_id));
  update app.hr_records set voided = true, note = left(coalesce(note,'') || ' [ملغى: ' || p_reason || ']', 1000)
  where id = p_id;
end $$;

create or replace function app.employee_location(p_emp uuid) returns uuid
language sql stable security definer set search_path = app, pg_temp as $$
  select location_id from app.employees where id = p_emp
$$;

-- ---------------------------------------------------------------------
-- RLS
-- ---------------------------------------------------------------------
do $$ declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'app' loop
    execute format('alter table app.%I enable row level security', t);
  end loop;
end $$;

-- مرجعيات: قراءة لكل مستخدم فعّال، كتابة بصلاحية
create policy r on app.locations   for select using (app.is_active_user());
create policy w on app.locations   for all using (app.has_perm('admin.locations.manage')) with check (app.has_perm('admin.locations.manage'));
create policy r on app.units       for select using (app.is_active_user());
create policy w on app.units       for all using (app.has_perm('inventory.items.manage')) with check (app.has_perm('inventory.items.manage'));
create policy r on app.categories  for select using (app.is_active_user());
create policy w on app.categories  for all using (app.has_perm('inventory.items.manage')) with check (app.has_perm('inventory.items.manage'));
create policy r on app.suppliers   for select using (app.has_perm('inventory.view'));
create policy w on app.suppliers   for all using (app.has_perm('inventory.items.manage')) with check (app.has_perm('inventory.items.manage'));
create policy r on app.items       for select using (app.has_perm('inventory.view'));
create policy w on app.items       for all using (app.has_perm('inventory.items.manage')) with check (app.has_perm('inventory.items.manage'));
create policy r on app.hr_sections for select using (app.has_perm('hr.employees.view'));
create policy w on app.hr_sections for all using (app.has_perm('admin.roles.manage')) with check (app.has_perm('admin.roles.manage'));

create policy r on app.profiles    for select using (app.is_active_user() or id = auth.uid());
create policy r on app.permissions for select using (app.is_active_user());
create policy r on app.roles       for select using (app.is_active_user());
create policy r on app.role_permissions for select using (app.is_active_user());
create policy r on app.user_roles  for select using (user_id = auth.uid() or app.has_perm('admin.users.manage'));
create policy r on app.audit_log   for select using (app.has_perm('admin.audit.view'));

-- المخزون: قراءة حسب الموقع، الكتابة عبر الدوال فقط
create policy r on app.vouchers for select using (
  app.has_perm('inventory.view', from_location) or app.has_perm('inventory.view', to_location)
  or (from_location is null and to_location is null and app.has_perm('inventory.view')));
create policy r on app.voucher_lines for select using (exists (select 1 from app.vouchers v where v.id = voucher_id));
create policy r on app.ledger        for select using (app.has_perm('inventory.view', location_id));
create policy r on app.period_locks  for select using (app.has_perm('inventory.view', location_id));

-- السجل: قراءة/إضافة حسب موقع الموظف
create policy r on app.hr_records for select using (
  app.has_perm('hr.records.view', app.employee_location(employee_id)));
create policy i on app.hr_records for insert with check (
  created_by = auth.uid() and not voided and
  app.has_perm('hr.records.edit', app.employee_location(employee_id)) and
  (amount is null or app.has_perm('hr.salary.edit')));
-- employees / applicants: لا سياسات مباشرة ⇒ ممنوعة إلا عبر الدوال

-- ---------------------------------------------------------------------
-- منح على مستوى القاعدة
-- ---------------------------------------------------------------------
revoke all on all tables    in schema app from public, anon, authenticated;
revoke all on all sequences in schema app from public, anon, authenticated;
revoke execute on all functions in schema app from public, anon, authenticated;

grant select on app.locations, app.units, app.categories, app.suppliers, app.items, app.hr_sections,
                app.profiles, app.permissions, app.roles, app.role_permissions, app.user_roles,
                app.audit_log, app.vouchers, app.voucher_lines, app.ledger, app.period_locks,
                app.stock_balances, app.hr_records to authenticated;
grant insert, update on app.locations, app.units, app.categories, app.suppliers, app.items to authenticated;
grant insert on app.hr_records to authenticated;
grant usage on sequence app.item_code_seq to authenticated;

grant execute on function
  app.uid(), app.is_active_user(), app.employee_location(uuid), app.has_perm(text, uuid), app.next_item_code(),
  app.post_voucher(jsonb), app.reverse_voucher(uuid, text), app.lock_period(uuid, timestamptz),
  app.hr_list_employees(), app.hr_save_employee(jsonb), app.hr_month_report(date), app.hr_void_record(uuid, text),
  app.admin_create_role(text, text), app.admin_set_role_permission(uuid, text, boolean),
  app.admin_assign_role(uuid, uuid, uuid), app.admin_revoke_role(uuid), app.admin_set_user_active(uuid, boolean),
  app.my_permissions()
to authenticated;

-- ===== supabase/migrations/0005_pos_accounting.sql =====
-- =====================================================================
-- الكاشير + الورديات + المحاسبة + المنيو + الوصفات
-- يحل محل: «سيرفر الكاشير – النسخة 2» وأوراق المحاسبة في «جدول-منيو-فول-ونار»
-- مبادئ: الأسعار من الخادم (لا يثق بالسعر القادم من الشاشة)، الهوية من الخادم،
-- الخصم والإلغاء بصلاحية، والقيد المحاسبي يُنشأ تلقائياً عند إغلاق الوردية
-- ويجب أن يكون متوازناً (مدين = دائن) وإلا يُرفض.
-- =====================================================================

-- ---------- المنيو ----------
create table app.menu_categories (
  id    smallint generated always as identity primary key,
  name  text not null unique,
  sort  int not null default 0
);

create table app.menu_items (
  id           uuid primary key default gen_random_uuid(),
  category_id  smallint references app.menu_categories(id),
  name         text not null check (length(name) between 1 and 80),
  variant      text not null default '' check (length(variant) <= 40),   -- عادي / كعك / تورتيلا / وسط...
  price        numeric(8,3) not null check (price >= 0 and price <= 1000),
  available    boolean not null default true,
  location_id  uuid references app.locations(id),   -- null = كل الفروع
  sort         int not null default 0,
  updated_at   timestamptz not null default now(),
  unique (name, variant, location_id)
);

-- الوصفة: كم يستهلك الصنف من مواد المستودع (لحساب التكلفة والاستهلاك)
create table app.recipes (
  menu_item_id uuid not null references app.menu_items(id) on delete cascade,
  item_id      uuid not null references app.items(id),
  qty          numeric(12,4) not null check (qty > 0),
  primary key (menu_item_id, item_id)
);

-- ---------- طرق الدفع وربطها بالحسابات ----------
create table app.accounts (
  code   text primary key check (code ~ '^[0-9]{4}$'),
  name   text not null,
  type   text not null check (type in ('asset','liability','equity','revenue','expense')),
  active boolean not null default true
);

create table app.payment_methods (
  code         text primary key check (code ~ '^[a-z_]{2,20}$'),
  name         text not null,
  kind         text not null check (kind in ('cash','bank','app')),
  account_code text not null references app.accounts(code),
  active       boolean not null default true
);

create table app.expense_categories (
  id           smallint generated always as identity primary key,
  name         text not null unique,
  kind         text not null check (kind in ('withdraw','deposit')),
  account_code text not null references app.accounts(code),
  needs_approval boolean not null default false
);

-- ---------- الورديات ----------
create table app.shifts (
  id             uuid primary key default gen_random_uuid(),
  location_id    uuid not null references app.locations(id),
  cashier_id     uuid not null references app.profiles(id),
  opened_at      timestamptz not null default now(),
  opening_cash   numeric(10,3) not null check (opening_cash >= 0),
  closed_at      timestamptz,
  closed_by      uuid references app.profiles(id),
  counted_cash   numeric(10,3),
  visa_machine   numeric(10,3),
  expected_cash  numeric(10,3),
  cash_diff      numeric(10,3),
  notes          text check (length(notes) <= 1000),
  journal_id     uuid,
  status         text not null default 'open' check (status in ('open','closed'))
);
-- وردية مفتوحة واحدة لكل كاشير
create unique index shifts_one_open on app.shifts (cashier_id) where status = 'open';

create table app.sales (
  id           uuid primary key default gen_random_uuid(),
  shift_id     uuid not null references app.shifts(id),
  no           int not null,
  order_type   text not null check (order_type in ('dine_in','takeaway','delivery')),
  payment_code text not null references app.payment_methods(code),
  subtotal     numeric(10,3) not null check (subtotal >= 0),
  discount     numeric(10,3) not null default 0 check (discount >= 0),
  disc_reason  text check (length(disc_reason) <= 200),
  total        numeric(10,3) not null check (total >= 0),
  status       text not null default 'paid' check (status in ('paid','void')),
  void_reason  text check (length(void_reason) <= 200),
  voided_by    uuid references app.profiles(id),
  voided_at    timestamptz,
  source       text not null default 'pos' check (source in ('pos','web')),
  ref          text check (length(ref) <= 60),        -- رقم طلب التطبيق
  created_at   timestamptz not null default now(),
  created_by   uuid not null references app.profiles(id),
  unique (shift_id, no),
  check (total = subtotal - discount)
);

create table app.sale_lines (
  id           uuid primary key default gen_random_uuid(),
  sale_id      uuid not null references app.sales(id),
  menu_item_id uuid not null references app.menu_items(id),
  name         text not null,                 -- نسخة وقت البيع
  unit_price   numeric(8,3) not null,         -- من المنيو وقت البيع
  qty          int not null check (qty between 1 and 500),
  note         text check (length(note) <= 120),
  line_total   numeric(10,3) generated always as (unit_price * qty) stored
);
create index sale_lines_sale_idx on app.sale_lines (sale_id);

create table app.cash_moves (
  id           uuid primary key default gen_random_uuid(),
  shift_id     uuid not null references app.shifts(id),
  category_id  smallint not null references app.expense_categories(id),
  amount       numeric(10,3) not null check (amount > 0 and amount <= 10000),
  note         text check (length(note) <= 200),
  approved_by  uuid references app.profiles(id),
  status       text not null default 'active' check (status in ('active','void')),
  created_at   timestamptz not null default now(),
  created_by   uuid not null references app.profiles(id)
);

-- ---------- المحاسبة (قيد مزدوج) ----------
create sequence app.journal_no_seq;
create table app.journal_entries (
  id          uuid primary key default gen_random_uuid(),
  no          bigint not null unique default nextval('app.journal_no_seq'),
  date        date not null,
  memo        text not null check (length(memo) <= 300),
  source      text not null check (source in ('shift','purchase','manual','app_settlement','reversal')),
  source_ref  text,
  location_id uuid references app.locations(id),
  created_at  timestamptz not null default now(),
  created_by  uuid references app.profiles(id),
  unique (source, source_ref)               -- يمنع الترحيل المكرر (بدل «سجل الترحيل»)
);

create table app.journal_lines (
  id           bigint generated always as identity primary key,
  entry_id     uuid not null references app.journal_entries(id),
  account_code text not null references app.accounts(code),
  debit        numeric(12,3) not null default 0 check (debit >= 0),
  credit       numeric(12,3) not null default 0 check (credit >= 0),
  party        text check (length(party) <= 80),
  check ((debit = 0) <> (credit = 0))
);
create index journal_lines_entry_idx on app.journal_lines (entry_id);

-- القيد لازم يتوازن عند نهاية العملية
-- security definer: يفحص كل البنود حتى لو المستخدم ما بيقدر يقرأها
create or replace function app.check_balanced() returns trigger
language plpgsql security definer set search_path = app, pg_temp as $$
declare d numeric; c numeric; n int;
begin
  select coalesce(sum(debit),0), coalesce(sum(credit),0), count(*) into d, c, n
  from app.journal_lines where entry_id = new.entry_id;
  if n < 2 or d <> c then
    raise exception 'UNBALANCED_ENTRY: مدين % ≠ دائن %', d, c;
  end if;
  return null;
end $$;
-- فحص فوري داخل الدوال (الـ trigger المؤجل يبقى خط دفاع ثاني عند الـ commit)
create or replace function app.assert_balanced(p_entry uuid) returns void
language plpgsql security definer set search_path = app, pg_temp as $$
declare d numeric; c numeric; n int;
begin
  select coalesce(sum(debit),0), coalesce(sum(credit),0), count(*) into d, c, n from app.journal_lines where entry_id = p_entry;
  if n < 2 or d <> c then raise exception 'UNBALANCED_ENTRY: مدين % ≠ دائن %', d, c; end if;
end $$;

create constraint trigger t_balanced after insert on app.journal_lines
  deferrable initially deferred for each row execute function app.check_balanced();

-- السجلات المالية للإضافة فقط
create trigger t_append_only before update or delete on app.journal_entries for each row execute function app.deny_change();
create trigger t_append_only before update or delete on app.journal_lines   for each row execute function app.deny_change();
create trigger t_append_only before delete on app.sales      for each row execute function app.deny_change();
create trigger t_append_only before update or delete on app.sale_lines for each row execute function app.deny_change();
create trigger t_append_only before delete on app.cash_moves for each row execute function app.deny_change();
create trigger t_append_only before delete on app.shifts     for each row execute function app.deny_change();

create trigger t_audit after insert or update or delete on app.menu_items  for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.recipes     for each row execute function app.audit_trigger();
create trigger t_audit after insert or update on app.shifts     for each row execute function app.audit_trigger();
create trigger t_audit after update on app.sales      for each row execute function app.audit_trigger();   -- الإلغاء
create trigger t_audit after insert or update on app.cash_moves for each row execute function app.audit_trigger();
create trigger t_audit after insert on app.journal_entries for each row execute function app.audit_trigger();
create trigger t_touch before update on app.menu_items for each row execute function app.touch_updated_at();

-- =====================================================================
-- دوال الكاشير
-- =====================================================================
create or replace function app.pos_open_shift(p_location uuid, p_opening_cash numeric) returns uuid
language plpgsql security definer set search_path = app, pg_temp as $$
declare v uuid;
begin
  perform app.require_perm('pos.sell', p_location);
  if (select kind from app.locations where id = p_location and active) is distinct from 'branch' then
    raise exception 'BAD_INPUT: not a branch';
  end if;
  if p_opening_cash is null or p_opening_cash < 0 or p_opening_cash > 10000 then raise exception 'BAD_INPUT: opening cash'; end if;
  if exists (select 1 from app.shifts where cashier_id = auth.uid() and status = 'open') then
    raise exception 'SHIFT_ALREADY_OPEN';
  end if;
  insert into app.shifts(location_id, cashier_id, opening_cash) values (p_location, auth.uid(), p_opening_cash)
  returning id into v;
  return v;
end $$;

create or replace function app.my_open_shift() returns app.shifts
language sql stable security definer set search_path = app, pg_temp as $$
  select * from app.shifts where cashier_id = auth.uid() and status = 'open'
$$;

-- p = {order_type, payment, discount, disc_reason, ref, lines:[{menu_item_id, qty, note}]}
create or replace function app.pos_record_sale(p jsonb) returns jsonb
language plpgsql security definer set search_path = app, pg_temp as $$
declare
  s app.shifts%rowtype;
  v_id uuid; v_no int; v_sub numeric := 0; v_disc numeric := coalesce((p->>'discount')::numeric, 0);
  l jsonb; m app.menu_items%rowtype; q int;
begin
  select * into s from app.shifts where cashier_id = auth.uid() and status = 'open' for update;
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  perform app.require_perm('pos.sell', s.location_id);
  if jsonb_typeof(p->'lines') <> 'array' or jsonb_array_length(p->'lines') = 0 or jsonb_array_length(p->'lines') > 100 then
    raise exception 'BAD_INPUT: lines';
  end if;
  if not exists (select 1 from app.payment_methods where code = p->>'payment' and active) then raise exception 'BAD_INPUT: payment'; end if;
  if v_disc < 0 then raise exception 'BAD_INPUT: discount'; end if;
  if v_disc > 0 then
    perform app.require_perm('pos.discount', s.location_id);
    if coalesce(btrim(p->>'disc_reason'), '') = '' then raise exception 'BAD_INPUT: discount reason required'; end if;
  end if;

  select coalesce(max(no), 0) + 1 into v_no from app.sales where shift_id = s.id;
  insert into app.sales(shift_id, no, order_type, payment_code, subtotal, discount, disc_reason, total, ref, created_by)
  values (s.id, v_no, p->>'order_type', p->>'payment', 0, 0, null, 0, nullif(btrim(p->>'ref'),''), auth.uid())
  returning id into v_id;

  for l in select * from jsonb_array_elements(p->'lines') loop
    select * into m from app.menu_items where id = (l->>'menu_item_id')::uuid
      and available and (location_id is null or location_id = s.location_id);
    if not found then raise exception 'BAD_INPUT: menu item unavailable'; end if;
    q := (l->>'qty')::int;
    if q is null or q < 1 or q > 500 then raise exception 'BAD_INPUT: qty'; end if;
    insert into app.sale_lines(sale_id, menu_item_id, name, unit_price, qty, note)
      values (v_id, m.id, m.name || case when m.variant <> '' then ' – ' || m.variant else '' end, m.price, q,
              nullif(btrim(l->>'note'), ''));
    v_sub := v_sub + m.price * q;
  end loop;

  if v_disc > v_sub then raise exception 'BAD_INPUT: discount exceeds total'; end if;
  update app.sales set subtotal = v_sub, discount = v_disc, disc_reason = nullif(btrim(p->>'disc_reason'),''),
                       total = v_sub - v_disc
  where id = v_id;
  return jsonb_build_object('id', v_id, 'no', v_no, 'total', v_sub - v_disc);
end $$;

create or replace function app.pos_void_sale(p_sale uuid, p_reason text) returns void
language plpgsql security definer set search_path = app, pg_temp as $$
declare s app.shifts%rowtype;
begin
  select sh.* into s from app.sales x join app.shifts sh on sh.id = x.shift_id where x.id = p_sale;
  if not found then raise exception 'NOT_FOUND'; end if;
  perform app.require_perm('pos.void', s.location_id);
  if s.status <> 'open' then raise exception 'SHIFT_CLOSED: الإلغاء بعد الإغلاق يتم بقيد عكسي'; end if;
  if coalesce(btrim(p_reason),'') = '' then raise exception 'BAD_INPUT: reason required'; end if;
  update app.sales set status = 'void', void_reason = left(p_reason, 200), voided_by = auth.uid(), voided_at = now()
  where id = p_sale and status = 'paid';
  if not found then raise exception 'ALREADY_VOID'; end if;
end $$;

create or replace function app.pos_cash_move(p_category smallint, p_amount numeric, p_note text) returns uuid
language plpgsql security definer set search_path = app, pg_temp as $$
declare s app.shifts%rowtype; c app.expense_categories%rowtype; v uuid;
begin
  select * into s from app.shifts where cashier_id = auth.uid() and status = 'open';
  if not found then raise exception 'NO_OPEN_SHIFT'; end if;
  perform app.require_perm('pos.cash_move', s.location_id);
  select * into c from app.expense_categories where id = p_category;
  if not found then raise exception 'BAD_INPUT: category'; end if;
  if c.needs_approval then perform app.require_perm('pos.cash_approve', s.location_id); end if;
  insert into app.cash_moves(shift_id, category_id, amount, note, approved_by, created_by)
  values (s.id, c.id, p_amount, nullif(btrim(p_note),''), case when c.needs_approval then auth.uid() end, auth.uid())
  returning id into v;
  return v;
end $$;

-- إغلاق الوردية: يحسب الكاش المتوقع والفرق ويرحّل القيد تلقائياً
create or replace function app.pos_close_shift(p_shift uuid, p_counted numeric, p_visa_machine numeric default null, p_notes text default null)
returns jsonb
language plpgsql security definer set search_path = app, pg_temp as $$
declare
  s app.shifts%rowtype; v_cash numeric; v_dep numeric; v_wd numeric; v_exp numeric; v_diff numeric;
  v_sales numeric; v_je uuid; r record;
begin
  select * into s from app.shifts where id = p_shift for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if s.cashier_id <> auth.uid() then perform app.require_perm('pos.shift.close_any', s.location_id); end if;
  perform app.require_perm('pos.sell', s.location_id);
  if s.status <> 'open' then raise exception 'SHIFT_CLOSED'; end if;
  if p_counted is null or p_counted < 0 then raise exception 'BAD_INPUT: counted cash'; end if;

  select coalesce(sum(total) filter (where pm.kind = 'cash'), 0), coalesce(sum(total), 0)
    into v_cash, v_sales
    from app.sales x join app.payment_methods pm on pm.code = x.payment_code
    where x.shift_id = s.id and x.status = 'paid';
  select coalesce(sum(m.amount) filter (where c.kind = 'deposit'), 0), coalesce(sum(m.amount) filter (where c.kind = 'withdraw'), 0)
    into v_dep, v_wd
    from app.cash_moves m join app.expense_categories c on c.id = m.category_id
    where m.shift_id = s.id and m.status = 'active';

  v_exp  := s.opening_cash + v_cash + v_dep - v_wd;
  v_diff := p_counted - v_exp;

  -- القيد
  insert into app.journal_entries(date, memo, source, source_ref, location_id, created_by)
  values ((s.opened_at at time zone 'Asia/Amman' - interval '6 hours')::date,
          'وردية · ' || (select name from app.locations where id = s.location_id), 'shift', s.id::text, s.location_id, auth.uid())
  returning id into v_je;

  -- المبيعات: مدين حسب طريقة الدفع، دائن الإيرادات
  for r in select pm.account_code, sum(x.total) amt
           from app.sales x join app.payment_methods pm on pm.code = x.payment_code
           where x.shift_id = s.id and x.status = 'paid' group by pm.account_code having sum(x.total) > 0 loop
    insert into app.journal_lines(entry_id, account_code, debit) values (v_je, r.account_code, r.amt);
  end loop;
  if v_sales > 0 then insert into app.journal_lines(entry_id, account_code, credit) values (v_je, '4101', v_sales); end if;

  -- السحوبات والإيداعات
  for r in select c.kind, c.account_code, sum(m.amount) amt
           from app.cash_moves m join app.expense_categories c on c.id = m.category_id
           where m.shift_id = s.id and m.status = 'active' group by c.kind, c.account_code loop
    if r.kind = 'withdraw' then
      insert into app.journal_lines(entry_id, account_code, debit)  values (v_je, r.account_code, r.amt);
      insert into app.journal_lines(entry_id, account_code, credit) values (v_je, '1101', r.amt);
    else
      insert into app.journal_lines(entry_id, account_code, debit)  values (v_je, '1101', r.amt);
      insert into app.journal_lines(entry_id, account_code, credit) values (v_je, r.account_code, r.amt);
    end if;
  end loop;

  -- فرق الصندوق
  if v_diff > 0 then
    insert into app.journal_lines(entry_id, account_code, debit)  values (v_je, '1101', v_diff);
    insert into app.journal_lines(entry_id, account_code, credit) values (v_je, '5199', v_diff);
  elsif v_diff < 0 then
    insert into app.journal_lines(entry_id, account_code, debit)  values (v_je, '5199', -v_diff);
    insert into app.journal_lines(entry_id, account_code, credit) values (v_je, '1101', -v_diff);
  end if;

  -- وردية بدون أي حركة: لا قيد
  if not exists (select 1 from app.journal_lines where entry_id = v_je) then
    v_je := null;
  else
    perform app.assert_balanced(v_je);
  end if;

  update app.shifts set status = 'closed', closed_at = now(), closed_by = auth.uid(),
    counted_cash = p_counted, visa_machine = p_visa_machine, expected_cash = v_exp, cash_diff = v_diff,
    notes = nullif(btrim(p_notes),''), journal_id = v_je
  where id = s.id;

  return jsonb_build_object('expected_cash', v_exp, 'counted_cash', p_counted, 'cash_diff', v_diff,
                            'sales', v_sales, 'journal_id', v_je);
end $$;

-- قيد يدوي (مالية)
create or replace function app.acc_post_manual(p jsonb) returns uuid
language plpgsql security definer set search_path = app, pg_temp as $$
declare v uuid; l jsonb;
begin
  perform app.require_perm('accounting.post');
  if jsonb_array_length(p->'lines') < 2 or jsonb_array_length(p->'lines') > 50 then raise exception 'BAD_INPUT: lines'; end if;
  insert into app.journal_entries(date, memo, source, source_ref, location_id, created_by)
  values ((p->>'date')::date, left(btrim(p->>'memo'), 300), 'manual', gen_random_uuid()::text,
          nullif(p->>'location_id','')::uuid, auth.uid()) returning id into v;
  for l in select * from jsonb_array_elements(p->'lines') loop
    insert into app.journal_lines(entry_id, account_code, debit, credit, party)
    values (v, l->>'account', coalesce((l->>'debit')::numeric, 0), coalesce((l->>'credit')::numeric, 0), l->>'party');
  end loop;
  perform app.assert_balanced(v);
  return v;
end $$;

create or replace view app.trial_balance with (security_invoker = true) as
  select a.code, a.name, a.type, coalesce(sum(l.debit),0) as debit, coalesce(sum(l.credit),0) as credit,
         coalesce(sum(l.debit),0) - coalesce(sum(l.credit),0) as balance
  from app.accounts a left join app.journal_lines l on l.account_code = a.code
  group by a.code, a.name, a.type;

-- تكلفة الصنف من الوصفة (حسب آخر سعر شراء)
create or replace view app.menu_item_cost with (security_invoker = true) as
  select m.id as menu_item_id, m.name, m.variant, m.price,
         round(sum(r.qty * i.last_cost), 3) as cost,
         case when m.price > 0 then round(100 * sum(r.qty * i.last_cost) / m.price, 1) end as cost_pct
  from app.menu_items m join app.recipes r on r.menu_item_id = m.id join app.items i on i.id = r.item_id
  group by m.id, m.name, m.variant, m.price;

-- ---------- RLS ----------
alter table app.menu_categories   enable row level security;
alter table app.menu_items        enable row level security;
alter table app.recipes           enable row level security;
alter table app.accounts          enable row level security;
alter table app.payment_methods   enable row level security;
alter table app.expense_categories enable row level security;
alter table app.shifts            enable row level security;
alter table app.sales             enable row level security;
alter table app.sale_lines        enable row level security;
alter table app.cash_moves        enable row level security;
alter table app.journal_entries   enable row level security;
alter table app.journal_lines     enable row level security;

create policy r on app.menu_categories for select using (app.is_active_user());
create policy w on app.menu_categories for all using (app.has_perm('menu.manage')) with check (app.has_perm('menu.manage'));
create policy r on app.menu_items for select using (app.is_active_user());
create policy w on app.menu_items for all using (app.has_perm('menu.manage')) with check (app.has_perm('menu.manage'));
create policy r on app.recipes for select using (app.has_perm('menu.manage') or app.has_perm('inventory.cost.view'));
create policy w on app.recipes for all using (app.has_perm('menu.manage')) with check (app.has_perm('menu.manage'));
create policy r on app.payment_methods    for select using (app.is_active_user());
create policy r on app.expense_categories for select using (app.is_active_user());
create policy r on app.accounts for select using (app.has_perm('accounting.view'));
create policy w on app.accounts for all using (app.has_perm('accounting.post')) with check (app.has_perm('accounting.post'));

-- الكاشير يشوف ورديته، المشرف/المدير حسب الفرع
create policy r on app.shifts for select using (cashier_id = auth.uid() or app.has_perm('pos.reports.view', location_id));
create policy r on app.sales  for select using (exists (select 1 from app.shifts s where s.id = shift_id));
create policy r on app.sale_lines for select using (exists (select 1 from app.sales x where x.id = sale_id));
create policy r on app.cash_moves for select using (exists (select 1 from app.shifts s where s.id = shift_id));
create policy r on app.journal_entries for select using (app.has_perm('accounting.view'));
create policy r on app.journal_lines   for select using (app.has_perm('accounting.view'));

grant select on app.menu_categories, app.menu_items, app.recipes, app.accounts, app.payment_methods,
                app.expense_categories, app.shifts, app.sales, app.sale_lines, app.cash_moves,
                app.journal_entries, app.journal_lines, app.trial_balance, app.menu_item_cost to authenticated;
grant insert, update on app.menu_categories, app.menu_items, app.accounts to authenticated;
grant insert, update, delete on app.recipes to authenticated;
grant execute on function app.pos_open_shift(uuid, numeric), app.my_open_shift(), app.pos_record_sale(jsonb),
  app.pos_void_sale(uuid, text), app.pos_cash_move(smallint, numeric, text),
  app.pos_close_shift(uuid, numeric, numeric, text), app.acc_post_manual(jsonb) to authenticated;

-- ===== supabase/migrations/0006_hardening.sql =====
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

-- ===== supabase/seed/10_reference.sql =====
-- المواقع (الفرع الأول = إربد مول، الفرع الثاني = مجمع عمان)
insert into app.locations(code, name, kind, sort) values
  ('wh',      'المستودع',        'warehouse', 1),
  ('irbid',   'فرع إربد مول',     'branch',    2),
  ('amman',   'فرع مجمع عمان',    'branch',    3),
  ('kitchen', 'المشغل المركزي',   'kitchen',   4);

insert into app.units(name) values
  ('كرتونة'),('كغ'),('كيس'),('جرة'),('حبة'),('ربطة'),('علبة'),('سطل'),('تنكة'),('لتر'),('باكيت'),('طبق'),('رول');

insert into app.categories(name) values
  ('خضار'),('لحوم'),('مجمدات'),('مواد خام'),('بهارات'),('خبز'),('ألبان وأجبان'),
  ('مشروبات'),('تغليف'),('تنظيف'),('تشغيل'),('قرطاسية');

insert into app.suppliers(name) values ('أبو نشات الرفاعي'), ('حجاوي');

insert into app.hr_sections(name) values
  ('معلم مشغل'),('معلم تحضير'),('معلم بسطة'),('معلم صاج'),('معلم صاج فلافل'),('فلافل'),
  ('كاشير'),('عمال خدمة'),('خدمة'),('عامل مياومة'),('إدارة');

-- ---------- كتالوج الصلاحيات ----------
insert into app.permissions(key, module, name_ar, sensitive) values
  ('admin.owner',            'admin',     'صلاحيات المالك الكاملة', true),
  ('admin.users.manage',     'admin',     'إدارة المستخدمين وتعيين الأدوار', true),
  ('admin.roles.manage',     'admin',     'إنشاء الأدوار وتعديل صلاحياتها', true),
  ('admin.locations.manage', 'admin',     'إدارة الفروع والمواقع', false),
  ('admin.audit.view',       'admin',     'عرض سجل التدقيق', true),
  ('inventory.view',         'inventory', 'عرض الأرصدة والحركات', false),
  ('inventory.cost.view',    'inventory', 'عرض الأسعار والقيم', true),
  ('inventory.receive',      'inventory', 'استلام من مورد / مرتجع للمورد', false),
  ('inventory.transfer',     'inventory', 'صرف وتحويل بين المواقع', false),
  ('inventory.waste',        'inventory', 'تسجيل تالف', false),
  ('inventory.count',        'inventory', 'جرد', false),
  ('inventory.items.manage', 'inventory', 'إدارة الأصناف والموردين', false),
  ('inventory.reverse',      'inventory', 'إلغاء سند بسند عكسي', true),
  ('inventory.backdate',     'inventory', 'تسجيل حركة بتاريخ سابق', true),
  ('inventory.allow_negative','inventory','السماح برصيد سالب', true),
  ('inventory.lock_period',  'inventory', 'إقفال فترة بعد الجرد', true),
  ('hr.employees.view',      'hr',        'عرض الموظفين', false),
  ('hr.employees.edit',      'hr',        'إضافة/تعديل الموظفين', false),
  ('hr.pii.view',            'hr',        'عرض الرقم الوطني والهاتف والعنوان', true),
  ('hr.pii.edit',            'hr',        'تعديل البيانات الشخصية', true),
  ('hr.salary.view',         'hr',        'عرض الرواتب والتقرير الشهري', true),
  ('hr.salary.edit',         'hr',        'تعديل الرواتب والسلف والخصومات', true),
  ('hr.records.view',        'hr',        'عرض سجل الحضور والإنذارات', false),
  ('hr.records.edit',        'hr',        'إضافة سجل حضور/إنذار/تقييم', false),
  ('hr.applicants.view',     'hr',        'عرض المتقدمين', true),
  ('hr.applicants.edit',     'hr',        'تقييم المتقدمين وتغيير المرحلة', false);

-- ---------- الأدوار الافتراضية (يعدّلها المالك من اللوحة) ----------
insert into app.roles(key, name_ar, is_system) values
  ('owner',      'المالك',          true),
  ('manager',    'مدير عام',        false),
  ('hr',         'موارد بشرية',     false),
  ('finance',    'مالية',           false),
  ('storekeeper','أمين مستودع',     false),
  ('supervisor', 'مشرف فرع',        false),
  ('viewer',     'مشاهد',           false);

-- المالك: كل شيء
insert into app.role_permissions(role_id, permission_key)
  select r.id, p.key from app.roles r cross join app.permissions p where r.key = 'owner';

insert into app.role_permissions(role_id, permission_key)
  select r.id, x from app.roles r, unnest(case r.key
    when 'manager'     then array['admin.locations.manage','inventory.view','inventory.cost.view','inventory.receive',
                                  'inventory.transfer','inventory.waste','inventory.count','inventory.items.manage',
                                  'hr.employees.view','hr.employees.edit','hr.records.view','hr.records.edit',
                                  'hr.applicants.view','hr.applicants.edit']
    when 'hr'          then array['hr.employees.view','hr.employees.edit','hr.pii.view','hr.pii.edit',
                                  'hr.records.view','hr.records.edit','hr.applicants.view','hr.applicants.edit']
    when 'finance'     then array['inventory.view','inventory.cost.view','hr.employees.view','hr.salary.view',
                                  'hr.salary.edit','hr.records.view']
    when 'storekeeper' then array['inventory.view','inventory.receive','inventory.transfer','inventory.waste','inventory.count']
    when 'supervisor'  then array['inventory.view','inventory.transfer','inventory.waste','inventory.count',
                                  'hr.employees.view','hr.records.view','hr.records.edit']
    when 'viewer'      then array['inventory.view']
  end) as x
  where r.key <> 'owner';

-- ===== supabase/seed/20_items.sql =====
-- كتالوج الأصناف المبدئي (من جدول «مستودع فول ونار» بتاريخ 2026-12-03)
-- نُظِّف: حُذف صف العنوان «الصنف / التاريخ»، وأُزيل المكرر: بصل محشي، نعنع ناشف، كتشب شفرات، خس
-- وصُحّحت أخطاء إملائية: دفتر سند سصرف → دفتر سند صرف، علب 300 = غطاء → علب 300 + غطاء، علب 400 + غطء → علب 400 + غطاء، مخلل خيارؤ → مخلل خيار، صحن كرتون = غطاء → صحن كرتون + غطاء
-- الوحدة والقسم والحد الأدنى والسعر تُعبّأ من لوحة التحكم (القيم القديمة كانت مزاحة وغير صحيحة).
insert into app.items(name) values
  ('ملح'),
  ('بهارات بطاطا'),
  ('صودا'),
  ('زيت صن قولد'),
  ('زيت صويا'),
  ('قالب فلافل عادي'),
  ('قالب فلافل محشي'),
  ('زيت زيتون'),
  ('كاجو'),
  ('سمنة'),
  ('سمسم'),
  ('كمون'),
  ('فلفل اسود'),
  ('كتشب شفرات'),
  ('شوك بطاطا'),
  ('معالق بلاستيك'),
  ('دبس رمان'),
  ('كياس تمر'),
  ('لحمة'),
  ('جبنة موزاريلا'),
  ('جلفزات'),
  ('مشرط'),
  ('شفرات مشرط'),
  ('غاز'),
  ('جلن ماء'),
  ('قارورة ماء'),
  ('حمص'),
  ('فول'),
  ('مسبحة'),
  ('متبل'),
  ('حمص بيروتي'),
  ('عجينة فلافل'),
  ('قلاية بندورة'),
  ('حمص حب'),
  ('تتبيلة'),
  ('طبق بيض'),
  ('بصل محشي'),
  ('خيار'),
  ('بندورة'),
  ('خس'),
  ('باذنجان'),
  ('علب ميونيز'),
  ('كياس نفايات'),
  ('شرحات بلاستيك'),
  ('رول فاين'),
  ('علب زيت'),
  ('مخلل مشكل'),
  ('سائل جلي'),
  ('معطر'),
  ('كلور'),
  ('ليف جلي'),
  ('خريس'),
  ('شرايط بسطة'),
  ('شرايط زجاج'),
  ('شرايط ارضيات'),
  ('مكنسة ناعمة'),
  ('مكنسة خشنة'),
  ('قشاطة'),
  ('كياس فلافل كبير'),
  ('كياس فلافل وسط'),
  ('رول تغليف كبير'),
  ('رول تغليف صغير'),
  ('ملح ليمون'),
  ('نعنع ناشف'),
  ('تمر'),
  ('كاسات تمر + غطاء'),
  ('شلمونات'),
  ('كياس صيدلية صغير'),
  ('كياس صيدلية كبير'),
  ('كاسات شاي'),
  ('سكر'),
  ('شاي'),
  ('رول كاش'),
  ('رول طلبات'),
  ('تواريخ'),
  ('كبسات مكبس'),
  ('دفتر سند صرف'),
  ('رول فيزا'),
  ('كنزا'),
  ('ماتركس'),
  ('شرنك ماء'),
  ('علب 200 + غطاء'),
  ('علب 300 + غطاء'),
  ('علب 400 + غطاء'),
  ('بقدونس'),
  ('سماق'),
  ('شطة'),
  ('طحينية'),
  ('خبز الي'),
  ('خبز كعك'),
  ('خبز صاج'),
  ('خبز تورتيلا'),
  ('سلطة طحينية'),
  ('شرحات بندورة'),
  ('سلطة عادية'),
  ('مخلل لفت'),
  ('مخلل خيار'),
  ('زيتون اسود'),
  ('ميونيز'),
  ('كبدة'),
  ('نقانق مع بيض'),
  ('بيض مسلوق'),
  ('قصدير'),
  ('ورق سلفان'),
  ('ورق سندوش'),
  ('جبنة سائلة'),
  ('بطاطا'),
  ('صحن فتة كرستال + غطاء'),
  ('صحن كرتون + غطاء'),
  ('صحن فلين'),
  ('علب بطاطا'),
  ('زنجر حار'),
  ('زنجر حلو'),
  ('جبنة شيدر شرحات'),
  ('كياس تتبيلة');

-- ===== supabase/seed/30_pos_accounting.sql =====
-- دليل الحسابات (من ورقة «دليل الحسابات» الحالية؛ يراجعه المالك/المحاسب من اللوحة)
insert into app.accounts(code, name, type) values
  ('1101','الصندوق','asset'), ('1102','البنك (فيزا وكليك)','asset'), ('1201','ذمم تطبيقات التوصيل','asset'),
  ('1202','ذمم الموظفين (سلف)','asset'), ('1301','المخزون','asset'), ('1401','الأصول الثابتة','asset'),
  ('2101','الموردون','liability'), ('2102','رواتب مستحقة','liability'),
  ('3101','رأس المال','equity'), ('3201','الأرباح المحتجزة','equity'),
  ('4101','مبيعات الأكل','revenue'), ('4102','مبيعات التطبيقات','revenue'),
  ('5101','الخبز والمواد الخام','expense'), ('5102','الرواتب','expense'), ('5103','الكهرباء والمياه','expense'),
  ('5105','الغاز','expense'), ('5106','مصاريف تشغيل','expense'), ('5107','أطعمة الموظفين','expense'),
  ('5108','عمولات التطبيقات','expense'), ('5199','فروقات الصندوق','expense');

insert into app.payment_methods(code, name, kind, account_code) values
  ('cash','كاش','cash','1101'), ('visa','فيزا','bank','1102'), ('click','كليك','bank','1102'),
  ('talabat','طلبات','app','1201'), ('careem','كريم','app','1201'), ('maestro','مايسترو','app','1201'),
  ('ashyai','أشيائي','app','1201');

insert into app.expense_categories(name, kind, account_code, needs_approval) values
  ('خضار','withdraw','5101',false), ('خبز ومواد خام','withdraw','5101',false), ('غاز','withdraw','5105',false),
  ('أطعمة موظفين','withdraw','5107',false), ('مصاريف تشغيل','withdraw','5106',false),
  ('سلفة موظف','withdraw','1202',true), ('مصاري من الإدارة','deposit','3101',false);

insert into app.permissions(key, module, name_ar, sensitive) values
  ('pos.sell',            'pos',        'البيع وفتح/إغلاق ورديته', false),
  ('pos.discount',        'pos',        'إعطاء خصم', false),
  ('pos.void',            'pos',        'إلغاء طلب', true),
  ('pos.cash_move',       'pos',        'سحب/إيداع من الصندوق', false),
  ('pos.cash_approve',    'pos',        'الموافقة على السلف والسحوبات الخاصة', true),
  ('pos.shift.close_any', 'pos',        'إغلاق وردية موظف آخر', true),
  ('pos.reports.view',    'pos',        'تقارير المبيعات والورديات', false),
  ('menu.manage',         'menu',       'تعديل المنيو والأسعار والوصفات', false),
  ('accounting.view',     'accounting', 'عرض القيود وميزان المراجعة', true),
  ('accounting.post',     'accounting', 'قيود يدوية وتعديل دليل الحسابات', true);

insert into app.role_permissions(role_id, permission_key)
  select r.id, p.key from app.roles r, app.permissions p
  where r.key = 'owner' and p.module in ('pos','menu','accounting');

insert into app.roles(key, name_ar) values ('cashier', 'كاشير');
insert into app.role_permissions(role_id, permission_key)
  select r.id, x from app.roles r, unnest(case r.key
    when 'cashier'    then array['pos.sell','pos.cash_move']
    when 'supervisor' then array['pos.sell','pos.discount','pos.void','pos.cash_move','pos.cash_approve','pos.shift.close_any','pos.reports.view']
    when 'manager'    then array['pos.reports.view','menu.manage']
    when 'finance'    then array['pos.reports.view','accounting.view','accounting.post']
  end) as x
  where r.key in ('cashier','supervisor','manager','finance');

-- مفتاح التشفير: يُولَّد داخل Supabase ولا يمر على أحد
select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'pii_key', 'مفتاح تشفير البيانات الشخصية — خذ نسخة منه واحفظها خارج Supabase');
commit;
