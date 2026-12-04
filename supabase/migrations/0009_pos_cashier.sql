-- =====================================================================
-- الكاشير v4 (تصميم حمزة) على القاعدة المركزية
--  • العمل بدون نت: كل عملية إلها client_id، وإعادة الإرسال ما بتكرر شي
--  • «رمز المدير»: PIN شخصي لكل مشرف (مشفّر bcrypt) بيتحقق منه السيرفر
--    وبيعطي موافقة لمرة وحدة؛ مع قفل بعد 5 محاولات غلط
--  • إعدادات كل فرع (رأس/ذيل الفاتورة، حد السحب) من السيرفر
--  • استلام طلب الموقع بيصير بيع حقيقي بنفس أسعار الطلب
--  • شاشة البسطة: طلبات الفرع أول بأول للطباعة على طابعة البسطة
-- =====================================================================

-- صلاحية تتحقق لمستخدم معيّن (مش بس المستخدم الحالي)
create or replace function app.user_has_perm(p_user uuid, perm text, loc uuid default null) returns boolean
language sql stable security definer set search_path = app, pg_temp as $$
  select exists (select 1 from app.profiles p where p.id = p_user and p.active) and exists (
    select 1 from app.user_roles ur join app.role_permissions rp on rp.role_id = ur.role_id
    where ur.user_id = p_user and rp.permission_key = perm
      and (ur.location_id is null or loc is null or ur.location_id = loc))
$$;

-- ---------- إعدادات الفرع ----------
create table app.pos_settings (
  location_id uuid primary key references app.locations(id),
  header      text not null default 'مطعم فول ونار' check (length(header) <= 60),
  footer      text not null default 'صحتين وعافية – نوّرتونا' check (length(footer) <= 120),
  exp_limit   numeric(10,3) not null default 20 check (exp_limit >= 0 and exp_limit <= 10000),
  reset_hour  smallint not null default 6 check (reset_hour between 0 and 12),
  blind       boolean not null default true,
  updated_at  timestamptz not null default now()
);
alter table app.pos_settings enable row level security;
create policy r on app.pos_settings for select using (app.is_active_user());
create policy w on app.pos_settings for update using (app.has_perm('pos.settings', location_id))
  with check (app.has_perm('pos.settings', location_id));
grant select, update on app.pos_settings to authenticated;
create trigger t_audit after update on app.pos_settings for each row execute function app.audit_trigger();
create trigger t_touch before update on app.pos_settings for each row execute function app.touch_updated_at();

-- ---------- بنود السحب والإيداع (نفس قائمة كاشير حمزة) ----------
alter table app.expense_categories drop constraint if exists expense_categories_name_key;
alter table app.expense_categories add column if not exists active boolean not null default true;
alter table app.expense_categories add column if not exists sort int not null default 100;
create unique index if not exists expense_categories_name_kind on app.expense_categories (name, kind);
-- ---------- رمز المدير (PIN) ----------
create table app.pos_pins (
  user_id    uuid primary key references app.profiles(id) on delete cascade,
  pin_hash   text not null,
  updated_at timestamptz not null default now()
);
alter table app.pos_pins enable row level security;     -- بدون سياسات: الوصول عبر الدوال بس

create table app.pos_approvals (
  id           uuid primary key default gen_random_uuid(),
  perm         text not null references app.permissions(key),
  location_id  uuid not null references app.locations(id),
  approver     uuid references app.profiles(id),
  requested_by uuid not null references app.profiles(id),
  ok           boolean not null,
  created_at   timestamptz not null default now(),
  expires_at   timestamptz not null default now() + interval '12 hours',
  used_at      timestamptz
);
create index pos_approvals_req on app.pos_approvals (requested_by, created_at desc);
alter table app.pos_approvals enable row level security;
create policy r on app.pos_approvals for select using (app.has_perm('pos.reports.view', location_id));
grant select on app.pos_approvals to authenticated;

create or replace function app.pos_set_my_pin(p_pin text) returns void
language plpgsql security definer set search_path = app, extensions, public, pg_temp as $$
begin
  if not app.is_active_user() then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if p_pin !~ '^\d{4,8}$' then raise exception 'BAD_INPUT: PIN لازم يكون 4 إلى 8 أرقام'; end if;
  if p_pin in ('1234','0000','1111','12345','123456','4321') then raise exception 'BAD_INPUT: رمز سهل كثير'; end if;
  insert into app.pos_pins(user_id, pin_hash) values (auth.uid(), crypt(p_pin, gen_salt('bf', 8)))
  on conflict (user_id) do update set pin_hash = excluded.pin_hash, updated_at = now();
  insert into app.audit_log(actor, action, table_name, row_id) values (auth.uid(), 'SET_PIN', 'pos_pins', auth.uid()::text);
end $$;

create or replace function app.pos_has_pin() returns boolean
language sql stable security definer set search_path = app, pg_temp as $$
  select exists (select 1 from app.pos_pins where user_id = auth.uid())
$$;

-- الكاشير بيطلب موافقة: المشرف بيكتب رمزه على نفس الجهاز
create or replace function app.pos_approve(p_location uuid, p_perm text, p_pin text) returns uuid
language plpgsql volatile security definer set search_path = app, extensions, public, pg_temp as $$
declare v_approver uuid; v_id uuid; r record;
begin
  perform app.require_perm('pos.sell', p_location);
  if p_perm not in ('pos.discount','pos.void','pos.cash_approve','pos.settings','pos.reports.view') then
    raise exception 'BAD_INPUT: perm';
  end if;
  if (select count(*) from app.pos_approvals
       where requested_by = auth.uid() and not ok and created_at > now() - interval '10 minutes') >= 5 then
    raise exception 'PIN_LOCKED: محاولات كثيرة غلط، استنى 10 دقايق';
  end if;
  if coalesce(p_pin, '') ~ '^\d{4,8}$' then
    for r in select pp.user_id, pp.pin_hash from app.pos_pins pp loop
      if r.pin_hash = crypt(p_pin, r.pin_hash) and app.user_has_perm(r.user_id, p_perm, p_location) then
        v_approver := r.user_id; exit;
      end if;
    end loop;
  end if;
  insert into app.pos_approvals(perm, location_id, approver, requested_by, ok)
  values (p_perm, p_location, v_approver, auth.uid(), v_approver is not null) returning id into v_id;
  if v_approver is null then
    return null;           -- الرمز غلط (المحاولة انسجلت؛ ما بنرمي خطأ عشان ما تنلغي)
  end if;
  return v_id;
end $$;

-- بيرجع مين وافق: المستخدم نفسه إذا معه الصلاحية، أو صاحب الموافقة (مرة وحدة)
create or replace function app.consume_approval(p_id uuid, p_perm text, p_loc uuid) returns uuid
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare v app.pos_approvals%rowtype;
begin
  if app.has_perm(p_perm, p_loc) then return auth.uid(); end if;
  if p_id is null then raise exception 'FORBIDDEN: % (بدها رمز مدير)', p_perm using errcode = '42501'; end if;
  update app.pos_approvals set used_at = now()
   where id = p_id and ok and perm = p_perm and location_id = p_loc and requested_by = auth.uid()
     and used_at is null and expires_at > now()
  returning * into v;
  if not found then raise exception 'FORBIDDEN: % (الموافقة مش صالحة)', p_perm using errcode = '42501'; end if;
  return v.approver;
end $$;

-- ---------- أعمدة الكاشير ----------
alter table app.shifts
  add column client_id uuid unique,
  add column client_opened_at timestamptz;
alter table app.sales
  add column client_id    uuid unique,
  add column local_no     int,
  add column note         text check (length(note) <= 300),
  add column cash_in      numeric(10,3) check (cash_in >= 0),
  add column sold_at      timestamptz,
  add column approved_by  uuid references app.profiles(id),
  add column web_order_id uuid unique references app.web_orders(id);
alter table app.cash_moves
  add column client_id   uuid unique,
  add column void_reason text check (length(void_reason) <= 200),
  add column voided_by   uuid references app.profiles(id);
alter table app.web_orders
  add column reject_reason text check (length(reject_reason) <= 200);
create index sales_loc_time on app.sales (created_at desc);

-- وقت الجهاز (لو كان بدون نت) بنقبله إذا منطقي، وإلا وقت السيرفر
create or replace function app.client_time(p text, p_floor timestamptz) returns timestamptz
language plpgsql immutable as $$
declare t timestamptz;
begin
  begin t := p::timestamptz; exception when others then return null; end;
  if t is null or t < p_floor - interval '5 minutes' or t > now() + interval '5 minutes' then return null; end if;
  return t;
end $$;
alter function app.client_time(text, timestamptz) volatile;
alter function app.client_time(text, timestamptz) set search_path = app, pg_temp;

-- ---------- المنيو للكاشير ----------
create or replace function app.pos_menu(p_location uuid) returns table (
  id uuid, category text, cat_sort int, name text, variant text, price numeric, available boolean, note text, sort int)
language plpgsql stable security definer set search_path = app, pg_temp as $$
begin
  perform app.require_perm('pos.sell', p_location);
  return query
    select m.id, c.name, c.sort, m.name, m.variant, m.price, m.available, m.note, m.sort
    from app.menu_items m join app.menu_categories c on c.id = m.category_id
    where m.location_id is null or m.location_id = p_location
    order by c.sort, m.sort, m.name, m.variant;
end $$;

-- كل اللي بيحتاجه الكاشير عند التشغيل
create or replace function app.pos_boot(p_location uuid) returns jsonb
language plpgsql stable security definer set search_path = app, pg_temp as $$
declare s app.shifts%rowtype;
begin
  perform app.require_perm('pos.sell', p_location);
  select * into s from app.shifts where cashier_id = auth.uid() and status = 'open';
  return jsonb_build_object(
    'me', (select jsonb_build_object('id', id, 'name', full_name) from app.profiles where id = auth.uid()),
    'location', (select jsonb_build_object('id', id, 'code', code, 'name', name) from app.locations where id = p_location),
    'settings', (select to_jsonb(x) - 'location_id' - 'updated_at' from app.pos_settings x where x.location_id = p_location),
    'perms', (select coalesce(jsonb_agg(distinct permission_key), '[]') from app.my_permissions()
               where location_id is null or location_id = p_location),
    'payments', (select jsonb_agg(jsonb_build_object('code', code, 'name', name, 'kind', kind) order by kind, name)
                 from app.payment_methods where active),
    'cats', (select jsonb_agg(jsonb_build_object('name', name, 'kind', kind, 'approval', needs_approval) order by kind, sort)
             from app.expense_categories where active),
    'has_pin', app.pos_has_pin(),
    'open_shift', case when s.id is null then null else jsonb_build_object(
        'id', s.id, 'client_id', s.client_id, 'location_id', s.location_id, 'opened_at', s.opened_at,
        'opening_cash', s.opening_cash) end);
end $$;

-- ---------- فتح الوردية (مرة وحدة حتى لو انبعتت مرتين) ----------
create or replace function app.pos_open_shift2(p jsonb) returns uuid
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare v_cid uuid := (p->>'client_id')::uuid; v_loc uuid := (p->>'location_id')::uuid; v uuid; c numeric;
begin
  if v_cid is null then raise exception 'BAD_INPUT: client_id'; end if;
  select id into v from app.shifts where client_id = v_cid;
  if found then return v; end if;
  c := coalesce((p->>'opening_cash')::numeric, 0);
  v := app.pos_open_shift(v_loc, c);
  update app.shifts set client_id = v_cid,
         client_opened_at = app.client_time(p->>'opened_at', now() - interval '3 days')
   where id = v;
  return v;
end $$;

create or replace function app.shift_by_client(p_cid uuid) returns app.shifts
language plpgsql stable security definer set search_path = app, pg_temp as $$
declare s app.shifts%rowtype;
begin
  select * into s from app.shifts where client_id = p_cid;
  if not found then raise exception 'NO_SHIFT: الوردية لسا ما انرفعت'; end if;
  if s.cashier_id <> auth.uid() and not app.has_perm('pos.shift.close_any', s.location_id) then
    raise exception 'FORBIDDEN: shift' using errcode = '42501';
  end if;
  return s;
end $$;

-- ---------- البيع ----------
-- p = {client_id, shift (client_id), order_type, payment, discount, disc_reason, approval, ref, note,
--      cash_in, local_no, time, lines:[{menu_item_id, qty, note}]}
create or replace function app.pos_record_sale2(p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare
  s app.shifts%rowtype; x app.sales%rowtype;
  v_cid uuid := (p->>'client_id')::uuid;
  v_id uuid; v_no int; v_sub numeric := 0; v_disc numeric := coalesce((p->>'discount')::numeric, 0);
  v_appr uuid; l jsonb; m app.menu_items%rowtype; q int;
begin
  if v_cid is null then raise exception 'BAD_INPUT: client_id'; end if;
  select * into x from app.sales where client_id = v_cid;
  if found then return jsonb_build_object('id', x.id, 'no', x.no, 'total', x.total, 'dup', true); end if;

  s := app.shift_by_client((p->>'shift')::uuid);
  if s.status <> 'open' then raise exception 'SHIFT_CLOSED'; end if;
  if s.cashier_id <> auth.uid() then raise exception 'FORBIDDEN: not your shift' using errcode = '42501'; end if;
  perform app.require_perm('pos.sell', s.location_id);
  if jsonb_typeof(p->'lines') <> 'array' or jsonb_array_length(p->'lines') = 0 or jsonb_array_length(p->'lines') > 100 then
    raise exception 'BAD_INPUT: lines';
  end if;
  if p->>'order_type' not in ('dine_in','takeaway','delivery') then raise exception 'BAD_INPUT: order_type'; end if;
  if not exists (select 1 from app.payment_methods where code = p->>'payment' and active) then raise exception 'BAD_INPUT: payment'; end if;
  if v_disc < 0 then raise exception 'BAD_INPUT: discount'; end if;
  if v_disc > 0 then
    v_appr := app.consume_approval(nullif(p->>'approval','')::uuid, 'pos.discount', s.location_id);
    if coalesce(btrim(p->>'disc_reason'), '') = '' then raise exception 'BAD_INPUT: discount reason required'; end if;
  end if;

  select coalesce(max(no), 0) + 1 into v_no from app.sales where shift_id = s.id;
  insert into app.sales(shift_id, no, order_type, payment_code, subtotal, discount, total, ref, created_by,
                        client_id, local_no, note, cash_in, sold_at, approved_by)
  values (s.id, v_no, p->>'order_type', p->>'payment', 0, 0, 0, left(nullif(btrim(p->>'ref'),''), 60), auth.uid(),
          v_cid, nullif(p->>'local_no','')::int, left(nullif(btrim(p->>'note'),''), 300),
          nullif(p->>'cash_in','')::numeric, coalesce(app.client_time(p->>'time', s.opened_at), now()), v_appr)
  returning id into v_id;

  for l in select * from jsonb_array_elements(p->'lines') loop
    -- الصنف لازم يكون موجود ومسموح بالفرع (التوفر بيتحكم فيه الكاشير وقت البيع، حتى لو بدون نت)
    select * into m from app.menu_items where id = (l->>'menu_item_id')::uuid
      and (location_id is null or location_id = s.location_id);
    if not found then raise exception 'BAD_INPUT: menu item'; end if;
    q := (l->>'qty')::int;
    if q is null or q < 1 or q > 500 then raise exception 'BAD_INPUT: qty'; end if;
    insert into app.sale_lines(sale_id, menu_item_id, name, unit_price, qty, note)
      values (v_id, m.id, m.name || case when m.variant <> '' then ' – ' || m.variant else '' end, m.price, q,
              left(nullif(btrim(l->>'note'), ''), 120));
    v_sub := v_sub + m.price * q;
  end loop;

  if v_disc > v_sub then v_disc := v_sub; end if;
  update app.sales set subtotal = v_sub, discount = v_disc,
         disc_reason = case when v_disc > 0 then left(btrim(p->>'disc_reason'), 200) end, total = v_sub - v_disc
   where id = v_id;
  return jsonb_build_object('id', v_id, 'no', v_no, 'total', v_sub - v_disc);
end $$;

-- إلغاء طلب: p = {client_id (للطلب), reason, approval}
create or replace function app.pos_void_sale2(p jsonb) returns void
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare x app.sales%rowtype; s app.shifts%rowtype; v_appr uuid;
begin
  select * into x from app.sales where client_id = (p->>'client_id')::uuid;
  if not found then raise exception 'NOT_FOUND: الطلب لسا ما انرفع'; end if;
  if x.status = 'void' then return; end if;
  select * into s from app.shifts where id = x.shift_id;
  if s.cashier_id <> auth.uid() and not app.has_perm('pos.void', s.location_id) then
    raise exception 'FORBIDDEN: pos.void' using errcode = '42501';
  end if;
  if s.status <> 'open' then raise exception 'SHIFT_CLOSED: الإلغاء بعد الإغلاق يتم بقيد عكسي'; end if;
  if coalesce(btrim(p->>'reason'),'') = '' then raise exception 'BAD_INPUT: reason required'; end if;
  v_appr := app.consume_approval(nullif(p->>'approval','')::uuid, 'pos.void', s.location_id);
  update app.sales set status = 'void', void_reason = left(btrim(p->>'reason'), 200), voided_by = v_appr, voided_at = now()
   where id = x.id;
end $$;

-- ---------- سحب / إيداع: p = {client_id, shift, kind (withdraw|deposit), category, amount, note, approval} ----------
create or replace function app.pos_cash_move2(p jsonb) returns uuid
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare s app.shifts%rowtype; c app.expense_categories%rowtype; v uuid; v_amt numeric; v_appr uuid; v_lim numeric;
begin
  select id into v from app.cash_moves where client_id = (p->>'client_id')::uuid;
  if found then return v; end if;
  if (p->>'client_id') is null then raise exception 'BAD_INPUT: client_id'; end if;
  s := app.shift_by_client((p->>'shift')::uuid);
  if s.status <> 'open' then raise exception 'SHIFT_CLOSED'; end if;
  if s.cashier_id <> auth.uid() then raise exception 'FORBIDDEN: not your shift' using errcode = '42501'; end if;
  perform app.require_perm('pos.cash_move', s.location_id);
  select * into c from app.expense_categories where name = p->>'category' and kind = p->>'kind';
  if not found then raise exception 'BAD_INPUT: category'; end if;
  v_amt := (p->>'amount')::numeric;
  if v_amt is null or v_amt <= 0 or v_amt > 10000 then raise exception 'BAD_INPUT: amount'; end if;
  if coalesce(btrim(p->>'note'), '') = '' then raise exception 'BAD_INPUT: البيان إجباري'; end if;
  select exp_limit into v_lim from app.pos_settings where location_id = s.location_id;
  if c.needs_approval or (c.kind = 'withdraw' and v_amt > coalesce(v_lim, 20)) then
    v_appr := app.consume_approval(nullif(p->>'approval','')::uuid, 'pos.cash_approve', s.location_id);
  end if;
  insert into app.cash_moves(shift_id, category_id, amount, note, approved_by, created_by, client_id, created_at)
  values (s.id, c.id, v_amt, left(btrim(p->>'note'), 200), v_appr, auth.uid(), (p->>'client_id')::uuid,
          coalesce(app.client_time(p->>'time', s.opened_at), now()))
  returning id into v;
  return v;
end $$;

create or replace function app.pos_void_cash_move(p jsonb) returns void
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare m app.cash_moves%rowtype; s app.shifts%rowtype; v_appr uuid;
begin
  select * into m from app.cash_moves where client_id = (p->>'client_id')::uuid;
  if not found then raise exception 'NOT_FOUND: الحركة لسا ما انرفعت'; end if;
  if m.status = 'void' then return; end if;
  select * into s from app.shifts where id = m.shift_id;
  if s.status <> 'open' then raise exception 'SHIFT_CLOSED'; end if;
  if s.cashier_id <> auth.uid() and not app.has_perm('pos.cash_approve', s.location_id) then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  v_appr := app.consume_approval(nullif(p->>'approval','')::uuid, 'pos.cash_approve', s.location_id);
  update app.cash_moves set status = 'void', voided_by = v_appr,
         void_reason = left(coalesce(nullif(btrim(p->>'reason'),''), 'إلغاء من الكاشير'), 200)
   where id = m.id;
end $$;

-- ---------- إغلاق الوردية: p = {shift (client_id), counted, visa, notes} ----------
create or replace function app.pos_close_shift2(p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare s app.shifts%rowtype;
begin
  s := app.shift_by_client((p->>'shift')::uuid);
  if s.status = 'closed' then
    return jsonb_build_object('expected_cash', s.expected_cash, 'counted_cash', s.counted_cash,
                              'cash_diff', s.cash_diff, 'journal_id', s.journal_id, 'dup', true);
  end if;
  return app.pos_close_shift(s.id, (p->>'counted')::numeric, nullif(p->>'visa','')::numeric, p->>'notes');
end $$;

-- ---------- طلبات الموقع ----------
-- استلام: بيصير بيع بنفس أسعار الطلب. p = {id, client_id, shift, payment, local_no}
create or replace function app.pos_accept_web_order(p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare w app.web_orders%rowtype; s app.shifts%rowtype; x app.sales%rowtype; v_id uuid; v_no int; l jsonb; v_pay text;
begin
  select * into x from app.sales where client_id = (p->>'client_id')::uuid;
  if found then return jsonb_build_object('id', x.id, 'no', x.no, 'total', x.total, 'dup', true); end if;
  select * into w from app.web_orders where id = (p->>'id')::uuid for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  s := app.shift_by_client((p->>'shift')::uuid);
  if s.status <> 'open' or s.cashier_id <> auth.uid() then raise exception 'FORBIDDEN: shift' using errcode = '42501'; end if;
  if s.location_id <> w.location_id then raise exception 'BAD_INPUT: طلب لفرع ثاني'; end if;
  perform app.require_perm('pos.web_orders', s.location_id);
  perform app.require_perm('pos.sell', s.location_id);
  if w.status <> 'new' then raise exception 'ALREADY_HANDLED: الطلب انستلم أو انرفض'; end if;
  v_pay := coalesce(nullif(p->>'payment',''), case w.payment when 'cliq' then 'click' else 'cash' end);
  if not exists (select 1 from app.payment_methods where code = v_pay and active) then raise exception 'BAD_INPUT: payment'; end if;

  select coalesce(max(no), 0) + 1 into v_no from app.sales where shift_id = s.id;
  insert into app.sales(shift_id, no, order_type, payment_code, subtotal, discount, total, ref, created_by, source,
                        client_id, local_no, note, sold_at, web_order_id)
  values (s.id, v_no, case w.order_type when 'delivery' then 'delivery' else 'takeaway' end, v_pay, w.total, 0, w.total,
          coalesce(w.client_ref, 'WEB-' || w.order_no), auth.uid(), 'web', (p->>'client_id')::uuid,
          nullif(p->>'local_no','')::int, left(w.note, 300), now(), w.id)
  returning id into v_id;
  for l in select * from jsonb_array_elements(w.lines) loop
    insert into app.sale_lines(sale_id, menu_item_id, name, unit_price, qty, note)
    values (v_id, (l->>'menu_item_id')::uuid,
            (l->>'name') || case when coalesce(l->>'variant','') <> '' then ' – ' || (l->>'variant') else '' end,
            (l->>'price')::numeric, (l->>'qty')::int, left(nullif(l->>'note',''), 120));
  end loop;
  update app.web_orders set status = 'accepted', handled_by = auth.uid(), handled_at = now() where id = w.id;
  return jsonb_build_object('id', v_id, 'no', v_no, 'total', w.total);
end $$;

create or replace function app.pos_reject_web_order(p_id uuid, p_reason text) returns void
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare w app.web_orders%rowtype;
begin
  select * into w from app.web_orders where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  perform app.require_perm('pos.web_orders', w.location_id);
  if coalesce(btrim(p_reason), '') = '' then raise exception 'BAD_INPUT: السبب إجباري'; end if;
  if w.status = 'rejected' then return; end if;
  if w.status <> 'new' then raise exception 'ALREADY_HANDLED'; end if;
  update app.web_orders set status = 'rejected', reject_reason = left(btrim(p_reason), 200),
         handled_by = auth.uid(), handled_at = now() where id = p_id;
end $$;

-- ---------- شاشة البسطة ----------
create or replace function app.pos_station_feed(p_location uuid, p_after timestamptz default null)
returns table (id uuid, created_at timestamptz, local_no int, no int, order_type text, source text, status text,
               note text, ref text, cashier text, lines jsonb)
language plpgsql stable security definer set search_path = app, pg_temp as $$
begin
  if not (app.has_perm('pos.station', p_location) or app.has_perm('pos.sell', p_location)) then
    raise exception 'FORBIDDEN: pos.station' using errcode = '42501';
  end if;
  return query
    select x.id, x.created_at, x.local_no, x.no, x.order_type, x.source, x.status, x.note, x.ref, pr.full_name,
           (select jsonb_agg(jsonb_build_object('name', sl.name, 'qty', sl.qty, 'note', sl.note) order by sl.id)
              from app.sale_lines sl where sl.sale_id = x.id)
    from app.sales x join app.shifts sh on sh.id = x.shift_id join app.profiles pr on pr.id = sh.cashier_id
    where sh.location_id = p_location
      and x.created_at > greatest(coalesce(p_after, now() - interval '30 minutes'), now() - interval '12 hours')
    order by x.created_at
    limit 200;
end $$;

-- ---------- الصلاحيات ----------
revoke execute on all functions in schema app from public, anon;
grant execute on function app.public_menu(), app.public_place_order(jsonb), app.public_place_order_v5(jsonb) to anon;
grant execute on function
  app.pos_set_my_pin(text), app.pos_has_pin(), app.pos_approve(uuid, text, text), app.pos_menu(uuid), app.pos_boot(uuid),
  app.pos_open_shift2(jsonb), app.pos_record_sale2(jsonb), app.pos_void_sale2(jsonb), app.pos_cash_move2(jsonb),
  app.pos_void_cash_move(jsonb), app.pos_close_shift2(jsonb), app.pos_accept_web_order(jsonb),
  app.pos_reject_web_order(uuid, text), app.pos_station_feed(uuid, timestamptz)
to authenticated;
revoke execute on function app.consume_approval(uuid, text, uuid), app.shift_by_client(uuid),
  app.user_has_perm(uuid, text, uuid), app.client_time(text, timestamptz) from authenticated;
