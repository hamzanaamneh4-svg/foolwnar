-- =====================================================================
-- الموقع العام: المنيو للزبائن + الطلب أونلاين
-- الزائر (anon) لا يلمس أي جدول. يستدعي دالتين فقط:
--   public_menu()         : المنيو المتوفر (بدون تكلفة ولا وصفات)
--   public_place_order()  : يسجّل طلب؛ الأسعار من القاعدة لا من المتصفح،
--                           الهاتف والعنوان والموقع مشفّرة، مع حد للتكرار.
-- الكاشير يشوف طلبات فرعه فقط بصلاحية pos.web_orders.
-- =====================================================================

alter table app.menu_items add column if not exists note text not null default '' check (length(note) <= 60);

create sequence app.web_order_seq;

create table app.web_orders (
  id            uuid primary key default gen_random_uuid(),
  order_no      bigint not null default nextval('app.web_order_seq') unique,
  location_id   uuid not null references app.locations(id),
  customer_name text check (length(customer_name) <= 40),
  phone_enc     bytea not null,
  phone_blind   text not null,
  order_type    text not null check (order_type in ('delivery','pickup')),
  address_enc   bytea,
  geo_enc       bytea,
  note          text check (length(note) <= 200),
  consent       boolean not null default false,
  lines         jsonb not null,           -- لقطة: الاسم والسعر والكمية والملاحظة وقت الطلب
  total         numeric(10,3) not null check (total >= 0),
  status        text not null default 'new' check (status in ('new','accepted','rejected','done')),
  handled_by    uuid references app.profiles(id),
  handled_at    timestamptz,
  created_at    timestamptz not null default now(),
  purge_after   date not null default (current_date + 90)   -- حذف بيانات الزبون الشخصية بعد 90 يوم
);
create index web_orders_loc_time on app.web_orders (location_id, created_at desc);
create index web_orders_phone_time on app.web_orders (phone_blind, created_at desc);
create trigger t_audit after insert or update or delete on app.web_orders for each row execute function app.audit_trigger();
alter table app.web_orders enable row level security;   -- لا سياسات: الوصول عبر الدوال فقط

-- ---------- المنيو العام ----------
create or replace function app.public_menu() returns table (
  category text, cat_sort int, name text, variant text, price numeric, available boolean, note text, sort int, branches text[]
)
language sql stable security definer set search_path = app, pg_temp as $$
  select c.name, c.sort, m.name, m.variant, m.price, m.available, m.note, m.sort,
         case when m.location_id is null then null else array[l.code] end
  from app.menu_items m
  join app.menu_categories c on c.id = m.category_id
  left join app.locations l on l.id = m.location_id
  order by c.sort, m.sort, m.name, m.variant
$$;

-- ---------- تسجيل طلب من الموقع ----------
create or replace function app.public_place_order(p jsonb) returns bigint
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare
  v_loc   app.locations%rowtype;
  v_phone text := regexp_replace(coalesce(p->>'phone',''), '\D', '', 'g');
  v_type  text := p->>'type';
  v_blind text;
  l jsonb; m app.menu_items%rowtype; q int; v_note text;
  v_lines jsonb := '[]'::jsonb; v_total numeric := 0; v_no bigint;
begin
  select * into v_loc from app.locations where code = p->>'branch' and kind = 'branch';
  if not found then raise exception 'BAD_INPUT: branch'; end if;

  -- 07XXXXXXXX أو 9627XXXXXXXX
  if v_phone ~ '^9627\d{8}$' then v_phone := '0' || substr(v_phone, 4); end if;
  if v_phone !~ '^07\d{8}$' then raise exception 'BAD_INPUT: phone'; end if;
  if v_type not in ('delivery','pickup') then raise exception 'BAD_INPUT: type'; end if;
  if v_type = 'delivery' and length(coalesce(p->>'address','')) < 4 and coalesce(p->>'geo','') = '' then
    raise exception 'BAD_INPUT: address';
  end if;
  if coalesce(p->>'geo','') <> '' and (p->>'geo') !~ '^-?\d{1,3}\.\d{1,7},-?\d{1,3}\.\d{1,7}$' then
    raise exception 'BAD_INPUT: geo';
  end if;
  if jsonb_typeof(p->'lines') <> 'array' or jsonb_array_length(p->'lines') not between 1 and 40 then
    raise exception 'BAD_INPUT: lines';
  end if;

  v_blind := app.blind(v_phone);
  -- حد التكرار: 3 طلبات لكل رقم كل 10 دقائق، و 120 طلب للفرع كل 10 دقائق
  if (select count(*) from app.web_orders where phone_blind = v_blind and created_at > now() - interval '10 minutes') >= 3
     or (select count(*) from app.web_orders where location_id = v_loc.id and created_at > now() - interval '10 minutes') >= 120 then
    raise exception 'RATE_LIMIT';
  end if;

  for l in select * from jsonb_array_elements(p->'lines') loop
    q := (l->>'qty')::int;
    if q is null or q not between 1 and 50 then raise exception 'BAD_INPUT: qty'; end if;
    select mi.* into m from app.menu_items mi join app.menu_categories c on c.id = mi.category_id
     where c.name = l->>'category' and mi.name = l->>'name' and mi.variant = coalesce(l->>'variant','')
       and (mi.location_id is null or mi.location_id = v_loc.id)
     order by mi.location_id nulls last limit 1;
    if not found then raise exception 'UNKNOWN_ITEM: %', left(l->>'name', 60); end if;
    if not m.available then raise exception 'UNAVAILABLE: %', m.name; end if;
    v_note := left(btrim(coalesce(l->>'note','')), 80);
    v_lines := v_lines || jsonb_build_object('menu_item_id', m.id, 'name', m.name, 'variant', m.variant,
                                             'price', m.price, 'qty', q, 'note', nullif(v_note,''));
    v_total := v_total + m.price * q;
  end loop;

  insert into app.web_orders(location_id, customer_name, phone_enc, phone_blind, order_type, address_enc, geo_enc,
                             note, consent, lines, total)
  values (v_loc.id, nullif(left(btrim(coalesce(p->>'name','')), 40), ''), app.enc(v_phone), v_blind, v_type,
          case when v_type = 'delivery' then app.enc(left(btrim(coalesce(p->>'address','')), 150)) end,
          case when v_type = 'delivery' then app.enc(nullif(p->>'geo','')) end,
          nullif(left(btrim(coalesce(p->>'note','')), 200), ''), coalesce((p->>'consent')::boolean, false),
          v_lines, v_total)
  returning order_no into v_no;
  return v_no;
end $$;

-- ---------- شاشة الكاشير: طلبات الموقع لفرعه ----------
create or replace function app.pos_web_orders(p_location uuid, p_since timestamptz default now() - interval '24 hours')
returns table (id uuid, order_no bigint, created_at timestamptz, status text, customer_name text, phone text,
               order_type text, address text, geo text, note text, lines jsonb, total numeric)
language plpgsql stable security definer set search_path = app, pg_temp as $$
begin
  perform app.require_perm('pos.web_orders', p_location);
  return query
    select w.id, w.order_no, w.created_at, w.status, w.customer_name, app.dec(w.phone_enc), w.order_type,
           app.dec(w.address_enc), app.dec(w.geo_enc), w.note, w.lines, w.total
    from app.web_orders w
    where w.location_id = p_location and w.created_at >= p_since
    order by w.created_at desc;
end $$;

create or replace function app.pos_web_order_status(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = app, pg_temp as $$
declare v_loc uuid; v_old text;
begin
  select location_id, status into v_loc, v_old from app.web_orders where id = p_id for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  perform app.require_perm('pos.web_orders', v_loc);
  if not ((v_old = 'new' and p_status in ('accepted','rejected')) or (v_old = 'accepted' and p_status = 'done')) then
    raise exception 'BAD_TRANSITION: % -> %', v_old, p_status;
  end if;
  update app.web_orders set status = p_status, handled_by = auth.uid(), handled_at = now() where id = p_id;
end $$;

-- حذف بيانات الزبائن الشخصية المنتهية (يُشغَّل يومياً)
create or replace function app.purge_web_orders() returns int
language sql security definer set search_path = app, pg_temp as $$
  with u as (update app.web_orders set phone_enc = '\x'::bytea, address_enc = null, geo_enc = null, customer_name = null
             where purge_after < current_date and phone_enc <> '\x'::bytea returning 1)
  select count(*)::int from u
$$;

revoke execute on function app.public_menu(), app.public_place_order(jsonb), app.pos_web_orders(uuid, timestamptz),
  app.pos_web_order_status(uuid, text), app.purge_web_orders() from public;
grant usage on schema app to anon;
grant execute on function app.public_menu(), app.public_place_order(jsonb) to anon, authenticated;
grant execute on function app.pos_web_orders(uuid, timestamptz), app.pos_web_order_status(uuid, text) to authenticated;
