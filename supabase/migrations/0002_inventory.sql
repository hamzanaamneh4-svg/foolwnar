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
