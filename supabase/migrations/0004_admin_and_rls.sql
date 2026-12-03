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
