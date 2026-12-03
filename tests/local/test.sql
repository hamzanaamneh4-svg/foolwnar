-- اختبارات الأمان والمنطق. أي فشل يوقف التشغيل.
\set QUIET on
create function pg_temp.expect_error(q text, pat text) returns void language plpgsql as $$
begin
  execute q;
  raise exception 'TEST FAILED: expected error % for: %', pat, q;
exception when others then
  if sqlerrm like 'TEST FAILED%' then raise; end if;
  if sqlerrm !~ pat then raise exception 'TEST FAILED: got "%" expected "%" for: %', sqlerrm, pat, q; end if;
end $$;
create function pg_temp.ok(c boolean, msg text) returns void language plpgsql as $$
begin if not c then raise exception 'TEST FAILED: %', msg; end if; raise notice 'PASS: %', msg; end $$;
grant execute on function pg_temp.expect_error(text,text), pg_temp.ok(boolean,text) to authenticated;

-- المستخدمون
insert into auth.users values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000b2'),
                              ('00000000-0000-0000-0000-0000000000c3'),('00000000-0000-0000-0000-0000000000d4'),
                              ('00000000-0000-0000-0000-0000000000e5');
insert into app.profiles(id, full_name) values
  ('00000000-0000-0000-0000-0000000000a1','المالك'), ('00000000-0000-0000-0000-0000000000b2','أمين المستودع'),
  ('00000000-0000-0000-0000-0000000000c3','موارد بشرية'), ('00000000-0000-0000-0000-0000000000d4','مشرف إربد'),
  ('00000000-0000-0000-0000-0000000000e5','مدير مستخدمين');
-- تهيئة المالك الأول (تتم مرة وحدة من لوحة Supabase / سكربت الإعداد)
insert into app.user_roles(user_id, role_id) select '00000000-0000-0000-0000-0000000000a1', id from app.roles where key='owner';

\set owner '''{"sub":"00000000-0000-0000-0000-0000000000a1"}'''
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);

-- المالك يعيّن الأدوار من اللوحة
select app.admin_assign_role('00000000-0000-0000-0000-0000000000b2', (select id from app.roles where key='storekeeper'), (select id from app.locations where code='wh'));
select app.admin_assign_role('00000000-0000-0000-0000-0000000000c3', (select id from app.roles where key='hr'));
select app.admin_assign_role('00000000-0000-0000-0000-0000000000d4', (select id from app.roles where key='supervisor'), (select id from app.locations where code='irbid'));
select app.admin_create_role('user_admin', 'مسؤول مستخدمين');
select app.admin_set_role_permission((select id from app.roles where key='user_admin'), 'admin.users.manage', true);
select app.admin_assign_role('00000000-0000-0000-0000-0000000000e5', (select id from app.roles where key='user_admin'));
select pg_temp.ok((select count(*) from app.user_roles) = 5, 'owner assigns roles from dashboard');

-- ===== المستودع: أمين المستودع =====
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false);
select pg_temp.ok((select count(*) from app.items) = 115, 'storekeeper sees catalog (115 items)');
select app.post_voucher(jsonb_build_object('type','receive','to',(select id from app.locations where code='wh'),
  'supplier_id',(select id from app.suppliers where name='أبو نشات الرفاعي'),'invoice_no','1212',
  'lines', jsonb_build_array(jsonb_build_object('item_id',(select id from app.items where name='بطاطا'),'qty',10,'unit_cost',10.5))));
select app.post_voucher(jsonb_build_object('type','transfer','from',(select id from app.locations where code='wh'),
  'to',(select id from app.locations where code='irbid'),
  'lines', jsonb_build_array(jsonb_build_object('item_id',(select id from app.items where name='بطاطا'),'qty',3))));
select pg_temp.ok((select qty from app.stock_balances b join app.locations l on l.id=b.location_id
                   where l.code='wh' and item_id=(select id from app.items where name='بطاطا')) = 7, 'balance wh = 7');
select pg_temp.ok((select no from app.vouchers where type='transfer') = 'ص-0001', 'voucher numbering ص-0001');
select pg_temp.expect_error($q$select app.post_voucher(jsonb_build_object('type','transfer','from',(select id from app.locations where code='wh'),
  'to',(select id from app.locations where code='irbid'),
  'lines', jsonb_build_array(jsonb_build_object('item_id',(select id from app.items where name='بطاطا'),'qty',50))))$q$, 'INSUFFICIENT_STOCK');
select pg_temp.ok(true, 'cannot issue more than balance');
select pg_temp.expect_error($q$select app.post_voucher(jsonb_build_object('type','receive','to',(select id from app.locations where code='irbid'),
  'lines', jsonb_build_array(jsonb_build_object('item_id',(select id from app.items where name='بطاطا'),'qty',1))))$q$, 'FORBIDDEN');
select pg_temp.ok(true, 'storekeeper scoped to warehouse only');
select pg_temp.expect_error($q$select app.post_voucher(jsonb_build_object('type','receive','to',(select id from app.locations where code='wh'),
  'occurred_at', (now() - interval '3 days')::text,
  'lines', jsonb_build_array(jsonb_build_object('item_id',(select id from app.items where name='بطاطا'),'qty',1))))$q$, 'inventory.backdate');
select pg_temp.ok(true, 'backdating needs permission');
select pg_temp.expect_error($q$select app.post_voucher('{"type":"in\" onmouseover=x","to":null,"lines":[{"qty":1}]}')$q$, 'unknown type');
select pg_temp.ok(true, 'unknown movement type rejected (S-03)');
select pg_temp.expect_error($q$select app.post_voucher(jsonb_build_object('type','receive','to',(select id from app.locations where code='wh'),
  'lines', jsonb_build_array(jsonb_build_object('item_id',(select id from app.items where name='بطاطا'),'qty',-5))))$q$, 'qty');
select pg_temp.ok(true, 'negative qty rejected');
-- جرد: المعدود 5 ⇒ فرق -2 محفوظ
select app.post_voucher(jsonb_build_object('type','count','location',(select id from app.locations where code='wh'),
  'lines', jsonb_build_array(jsonb_build_object('item_id',(select id from app.items where name='بطاطا'),'qty',5))));
select pg_temp.ok((select count_diff from app.voucher_lines vl join app.vouchers v on v.id=vl.voucher_id where v.type='count') = -2, 'count diff stored (-2)');
-- الكتابة المباشرة ممنوعة
select pg_temp.expect_error($q$insert into app.ledger(voucher_id,line_id,item_id,location_id,delta,at) select voucher_id,line_id,item_id,location_id,999,now() from app.ledger limit 1$q$, 'permission denied');
select pg_temp.expect_error($q$update app.vouchers set note='x'$q$, 'permission denied');
select pg_temp.expect_error($q$delete from app.vouchers$q$, 'permission denied');
select pg_temp.ok(true, 'direct writes to ledger/vouchers denied (S-02)');
select pg_temp.ok((select created_by from app.vouchers limit 1) = '00000000-0000-0000-0000-0000000000b2', 'identity set by server (S-05)');
select pg_temp.expect_error($q$select app.reverse_voucher((select id from app.vouchers where type='transfer'), 'خطأ')$q$, 'FORBIDDEN');
select pg_temp.expect_error($q$select app.admin_assign_role('00000000-0000-0000-0000-0000000000b2',(select id from app.roles where key='owner'))$q$, 'FORBIDDEN');
select pg_temp.ok(true, 'storekeeper cannot reverse or self-promote');
select pg_temp.expect_error($q$select * from app.hr_list_employees()$q$, 'FORBIDDEN');
select pg_temp.ok((select count(*) from app.audit_log) = 0, 'storekeeper cannot read audit log');

-- ===== المالك: سند عكسي =====
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
select app.reverse_voucher((select id from app.vouchers where type='transfer'), 'تحويل بالغلط');
select pg_temp.ok((select qty from app.stock_balances b join app.locations l on l.id=b.location_id
                   where l.code='irbid' and item_id=(select id from app.items where name='بطاطا')) = 0, 'reversal restores irbid balance');
select pg_temp.expect_error($q$select app.reverse_voucher((select id from app.vouchers where type='transfer'), 'مرة ثانية')$q$, 'ALREADY_REVERSED');
select pg_temp.expect_error($q$update app.audit_log set action='x'$q$, 'permission denied');

-- ===== شؤون الموظفين =====
select app.hr_save_employee(jsonb_build_object('full_name','موظف إربد','location_id',(select id from app.locations where code='irbid'),
  'national_id','9991234567','phone','0791234567','salary','350'));
select app.hr_save_employee(jsonb_build_object('full_name','موظف عمان','location_id',(select id from app.locations where code='amman'),
  'national_id','9997654321','salary','400'));
reset role;
select pg_temp.ok((select bool_and(position('9991234567' in encode(national_id_enc,'escape')) = 0) from app.employees), 'national id encrypted at rest');
select pg_temp.ok((select count(*) from app.audit_log where table_name='employees' and new_data::text like '%9991234567%') = 0, 'audit log has no plaintext PII');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c3',false);
select pg_temp.ok((select national_id from app.hr_list_employees() where full_name='موظف إربد') = '9991234567', 'HR sees national id');
select pg_temp.ok((select salary from app.hr_list_employees() where full_name='موظف إربد') is null, 'HR does not see salary');
select pg_temp.expect_error($q$select app.hr_save_employee(jsonb_build_object('id',(select id from app.hr_list_employees() limit 1),'salary','9999'))$q$, 'hr.salary.edit');
select pg_temp.expect_error($q$select * from app.hr_month_report(current_date)$q$, 'FORBIDDEN');
select pg_temp.expect_error($q$select * from app.employees$q$, 'permission denied');
select pg_temp.ok(true, 'HR cannot edit/see salaries, no raw table access');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d4',false);
select pg_temp.ok((select count(*) from app.hr_list_employees()) = 1, 'Irbid supervisor sees Irbid employees only');
select pg_temp.ok((select national_id from app.hr_list_employees()) is null, 'supervisor does not see PII');
insert into app.hr_records(employee_id, type, date, created_by) select id, 'late', current_date, auth.uid() from app.hr_list_employees();
select pg_temp.expect_error($q$insert into app.hr_records(employee_id, type, date, created_by)
  select id, 'warning', current_date, auth.uid() from app.employees where full_name='موظف عمان'$q$, 'permission denied');
select pg_temp.expect_error($q$insert into app.hr_records(employee_id, type, date, amount, created_by)
  select id, 'deduction', current_date, 10, auth.uid() from app.hr_list_employees()$q$, 'row-level security');
select pg_temp.ok((select count(*) from app.hr_records) = 1, 'supervisor records only own branch, no money');

-- ===== منع تصعيد الصلاحيات =====
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e5',false);
select pg_temp.expect_error($q$select app.admin_assign_role('00000000-0000-0000-0000-0000000000e5',(select id from app.roles where key='finance'))$q$, 'NO_ESCALATION');
select pg_temp.expect_error($q$select app.admin_assign_role('00000000-0000-0000-0000-0000000000e5',(select id from app.roles where key='owner'))$q$, 'OWNER_ONLY');
select pg_temp.ok(true, 'user admin cannot escalate to finance/owner');
select app.admin_set_user_active('00000000-0000-0000-0000-0000000000d4', false);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d4',false);
select pg_temp.expect_error($q$select * from app.hr_list_employees()$q$, 'FORBIDDEN');
select pg_temp.ok(true, 'deactivated user loses all access immediately');

-- ===== المالك الأخير =====
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
select pg_temp.expect_error($q$select app.admin_revoke_role((select ur.id from app.user_roles ur join app.roles r on r.id=ur.role_id where r.key='owner'))$q$, 'LAST_OWNER');
select pg_temp.ok(true, 'cannot remove last owner');
select pg_temp.ok((select count(*) from app.hr_month_report(current_date)) = 2 and
                  (select net from app.hr_month_report(current_date) where full_name='موظف إربد') = 350, 'monthly payroll computed on server');
select pg_temp.ok((select count(*) from app.audit_log) > 10, 'owner reads audit log');
\echo 'ALL TESTS PASSED'
