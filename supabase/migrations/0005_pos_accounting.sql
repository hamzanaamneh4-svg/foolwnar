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
