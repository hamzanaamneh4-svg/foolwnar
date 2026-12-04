-- موقع المنيو v5 (حمزة): رقم الطلب اللي بيطلع للزبون (FN-xxxx) وطريقة الدفع (كاش/كليك)
alter table app.web_orders
  add column client_ref text check (client_ref ~ '^FN-\d{4}$'),
  add column payment    text not null default 'cash' check (payment in ('cash','cliq'));

create or replace function app.public_place_order_v5(p jsonb) returns bigint
language plpgsql volatile security definer set search_path = app, pg_temp as $$
declare v_no bigint;
begin
  v_no := app.public_place_order(p);
  update app.web_orders
     set client_ref = case when (p->>'ref') ~ '^FN-\d{4}$' then p->>'ref' end,
         payment    = case when p->>'pay' = 'cliq' then 'cliq' else 'cash' end
   where order_no = v_no;
  return v_no;
end $$;

drop function app.pos_web_orders(uuid, timestamptz);
create function app.pos_web_orders(p_location uuid, p_since timestamptz default now() - interval '24 hours')
returns table (id uuid, order_no bigint, client_ref text, created_at timestamptz, status text, customer_name text,
               phone text, order_type text, payment text, address text, geo text, note text, lines jsonb, total numeric)
language plpgsql stable security definer set search_path = app, pg_temp as $$
begin
  perform app.require_perm('pos.web_orders', p_location);
  return query
    select w.id, w.order_no, w.client_ref, w.created_at, w.status, w.customer_name, app.dec(w.phone_enc), w.order_type,
           w.payment, app.dec(w.address_enc), app.dec(w.geo_enc), w.note, w.lines, w.total
    from app.web_orders w
    where w.location_id = p_location and w.created_at >= p_since
    order by w.created_at desc;
end $$;

revoke execute on function app.public_place_order_v5(jsonb), app.pos_web_orders(uuid, timestamptz) from public;
grant execute on function app.public_place_order_v5(jsonb) to anon, authenticated;
grant execute on function app.pos_web_orders(uuid, timestamptz) to authenticated;
