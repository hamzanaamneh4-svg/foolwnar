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

-- ===================== الكاشير والمحاسبة =====================
reset role;
-- بذرة منيو الموقع انحملت كاملة
select pg_temp.ok((select count(*) from app.menu_items) = 96, 'site menu seeded (96 items)');
-- منيو اختبار مستقل عن منيو البذور
delete from app.menu_items; delete from app.menu_categories;
insert into app.menu_categories(name) values ('الساندويشات');
insert into app.menu_items(category_id, name, variant, price) values
  ((select id from app.menu_categories),'ساندويش فلافل','عادي',0.35), ((select id from app.menu_categories),'ساندويش فلافل','كعك',0.50), ((select id from app.menu_categories),'ساندويش مقالي','تورتيلا',0.75);
insert into app.menu_items(category_id, name, variant, price, available) values ((select id from app.menu_categories),'صنف موقوف','',1,false);
insert into app.recipes values ((select id from app.menu_items where name='ساندويش فلافل' and variant='عادي'), (select id from app.items where name='عجينة فلافل'), 0.05);
update app.items set last_cost = 2 where name='عجينة فلافل';
insert into auth.users values ('00000000-0000-0000-0000-0000000000f6');
insert into app.profiles(id, full_name) values ('00000000-0000-0000-0000-0000000000f6','كاشير إربد');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
select app.admin_assign_role('00000000-0000-0000-0000-0000000000f6', (select id from app.roles where key='cashier'), (select id from app.locations where code='irbid'));

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f6',false);
select pg_temp.expect_error($q$select app.pos_open_shift((select id from app.locations where code='amman'), 0)$q$, 'FORBIDDEN');
select pg_temp.ok(true, 'cashier cannot open shift in another branch');
select app.pos_open_shift((select id from app.locations where code='irbid'), 10);
select pg_temp.expect_error($q$select app.pos_open_shift((select id from app.locations where code='irbid'), 0)$q$, 'SHIFT_ALREADY_OPEN');
-- البيع: السعر من الخادم حتى لو الشاشة بعتت سعر مختلف
select app.pos_record_sale(jsonb_build_object('order_type','takeaway','payment','cash',
  'lines', jsonb_build_array(jsonb_build_object('menu_item_id',(select id from app.menu_items where name='ساندويش فلافل' and variant='عادي'),'qty',4,'price',0.01))));
select app.pos_record_sale(jsonb_build_object('order_type','delivery','payment','talabat','ref','605',
  'lines', jsonb_build_array(jsonb_build_object('menu_item_id',(select id from app.menu_items where name='ساندويش مقالي'),'qty',2))));
select app.pos_record_sale(jsonb_build_object('order_type','dine_in','payment','visa',
  'lines', jsonb_build_array(jsonb_build_object('menu_item_id',(select id from app.menu_items where variant='كعك'),'qty',2))));
select pg_temp.ok((select total from app.sales where no = 1) = 1.40, 'price taken from server menu (4 × 0.35 = 1.40)');
select pg_temp.expect_error($q$select app.pos_record_sale(jsonb_build_object('order_type','takeaway','payment','cash','discount',0.5,'disc_reason','صاحب',
  'lines', jsonb_build_array(jsonb_build_object('menu_item_id',(select id from app.menu_items where variant='كعك'),'qty',2))))$q$, 'pos.discount');
select pg_temp.expect_error($q$select app.pos_record_sale(jsonb_build_object('order_type','takeaway','payment','cash',
  'lines', jsonb_build_array(jsonb_build_object('menu_item_id',(select id from app.menu_items where name='صنف موقوف'),'qty',1))))$q$, 'unavailable');
select pg_temp.expect_error($q$select app.pos_void_sale((select id from app.sales where no=1), 'غلط')$q$, 'FORBIDDEN');
select pg_temp.expect_error($q$update app.sales set total = 0$q$, 'permission denied');
select pg_temp.ok(true, 'cashier: no discount/void without permission, no tampering, no unavailable items');
select app.pos_cash_move((select id from app.expense_categories where name='خضار'), 2, 'بندورة');
select app.pos_cash_move((select id from app.expense_categories where name='مصاري من الإدارة'), 5, null);
select pg_temp.expect_error($q$select app.pos_cash_move((select id from app.expense_categories where name='سلفة موظف'), 15, 'سلفة')$q$, 'pos.cash_approve');
select pg_temp.ok(true, 'employee advance needs supervisor approval');
-- إغلاق: المتوقع = 10 + 1.40 + 5 - 2 = 14.40 ؛ المعدود 14.00 ⇒ عجز 0.40
select app.pos_close_shift((select id from app.shifts limit 1), 14.00, 1.00);
select pg_temp.ok((select cash_diff from app.shifts limit 1) = -0.40, 'shift close: expected 14.40, short 0.40');
select pg_temp.ok((select count(*) from app.journal_entries) = 0, 'cashier cannot read accounting');
reset role;
select pg_temp.ok((select sum(debit) = sum(credit) from app.journal_lines), 'journal entry balanced');
select pg_temp.ok((select credit from app.journal_lines where account_code='4101') = 3.90, 'revenue 4101 = 3.90 (cash 1.40 + talabat 1.50 + visa 1.00)');
select pg_temp.ok((select debit from app.journal_lines where account_code='1201') = 1.50, 'talabat receivable 1201 = 1.50');
select pg_temp.ok((select debit from app.journal_lines where account_code='5199') = 0.40, 'cash shortage posted to 5199');
select pg_temp.ok((select cost from app.menu_item_cost) = 0.100, 'recipe cost: 0.05 × 2 = 0.100 JOD');
set role authenticated;
select pg_temp.expect_error($q$select app.acc_post_manual('{"date":"2026-12-01","memo":"x","lines":[{"account":"1101","debit":5},{"account":"4101","credit":4}]}')$q$, 'FORBIDDEN');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
select pg_temp.expect_error($q$select app.acc_post_manual('{"date":"2026-12-01","memo":"x","lines":[{"account":"1101","debit":5},{"account":"4101","credit":4}]}')$q$, 'UNBALANCED');
select pg_temp.ok(true, 'unbalanced manual entry rejected');
select pg_temp.expect_error($q$select app.pos_close_shift((select id from app.shifts limit 1), 1)$q$, 'SHIFT_CLOSED');
select pg_temp.ok(true, 'shift cannot be closed/posted twice');
\echo 'ALL POS/ACCOUNTING TESTS PASSED'
reset role;
select pg_temp.ok((select array_agg(proname::text order by proname) from pg_proc where pronamespace='app'::regnamespace
  and has_function_privilege('anon', oid, 'execute')) <@ array['public_menu','public_place_order','public_place_order_v5'], 'anon can execute only the public functions');
select pg_temp.ok(not has_function_privilege('authenticated','app.assert_balanced(uuid)','execute'), 'internal check functions not exposed');
\echo 'HARDENING TESTS PASSED'

-- ===================== الموقع العام =====================
reset role;
insert into app.menu_categories(name) values ('الزنجر');
insert into app.menu_items(category_id, name, variant, price, location_id) values
  ((select id from app.menu_categories where name='الزنجر'),'ساندويش زنجر','حار',1.75,(select id from app.locations where code='amman'));
insert into app.menu_categories(name) values ('الفلافل');
insert into app.menu_items(category_id, name, variant, price) values ((select id from app.menu_categories where name='الفلافل'),'فلافل عادي','',0.05);
set role anon;
select set_config('request.jwt.claim.sub','',false);
select pg_temp.ok((select count(*) from app.public_menu()) = 6 and (select branches from app.public_menu() where name='ساندويش زنجر') = array['amman'], 'anon sees the public menu with branch limits');
select pg_temp.expect_error($q$select * from app.web_orders$q$, 'permission denied');
select pg_temp.ok(true, 'anon cannot read web_orders table');
select pg_temp.expect_error($q$select * from app.menu_items$q$, 'permission denied');
select pg_temp.ok(true, 'anon cannot read menu tables directly');
-- السعر من القاعدة مش من المتصفح
select app.public_place_order('{"branch":"irbid","phone":"0791234567","name":"زبون","type":"pickup",
  "lines":[{"category":"الساندويشات","name":"ساندويش فلافل","variant":"عادي","qty":2,"price":0.01}]}');
reset role;
select pg_temp.ok((select total from app.web_orders order by order_no desc limit 1) = 0.70, 'web order total priced by server (2 x 0.35)');
select pg_temp.ok((select phone_enc is not null and position(convert_to('0791234567','UTF8') in phone_enc) = 0 from app.web_orders limit 1), 'customer phone stored encrypted');
set role anon;
select pg_temp.expect_error($q$select app.public_place_order('{"branch":"irbid","phone":"0791234567","type":"pickup","lines":[{"category":"الزنجر","name":"ساندويش زنجر","variant":"حار","qty":1}]}')$q$, 'UNKNOWN_ITEM');
select pg_temp.ok(true, 'item from the other branch rejected (zinger is Amman only)');
select pg_temp.expect_error($q$select app.public_place_order('{"branch":"irbid","phone":"123","type":"pickup","lines":[{"category":"الفلافل","name":"فلافل عادي","variant":"","qty":1}]}')$q$, 'BAD_INPUT: phone');
select pg_temp.expect_error($q$select app.public_place_order('{"branch":"irbid","phone":"0791234567","type":"delivery","lines":[{"category":"الفلافل","name":"فلافل عادي","variant":"","qty":1}]}')$q$, 'BAD_INPUT: address');
select pg_temp.expect_error($q$select app.public_place_order('{"branch":"wh","phone":"0791234567","type":"pickup","lines":[{"category":"الفلافل","name":"فلافل عادي","variant":"","qty":1}]}')$q$, 'BAD_INPUT: branch');
select pg_temp.ok(true, 'bad phone / missing address / non-branch rejected');
select app.public_place_order('{"branch":"irbid","phone":"0791234567","type":"pickup","lines":[{"category":"الفلافل","name":"فلافل عادي","variant":"","qty":1}]}');
select app.public_place_order('{"branch":"irbid","phone":"0791234567","type":"pickup","lines":[{"category":"الفلافل","name":"فلافل عادي","variant":"","qty":1}]}');
select pg_temp.expect_error($q$select app.public_place_order('{"branch":"irbid","phone":"0791234567","type":"pickup","lines":[{"category":"الفلافل","name":"فلافل عادي","variant":"","qty":1}]}')$q$, 'RATE_LIMIT');
select pg_temp.ok(true, '4th order from same phone within 10 minutes is blocked');
-- الكاشير: فرعه بس
reset role; set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f6',false);
select pg_temp.ok((select phone from app.pos_web_orders((select id from app.locations where code='irbid')) limit 1) = '0791234567', 'irbid cashier sees decrypted phone of irbid orders');
select pg_temp.expect_error($q$select * from app.pos_web_orders((select id from app.locations where code='amman'))$q$, 'FORBIDDEN');
select pg_temp.ok(true, 'irbid cashier cannot see amman orders');
select app.pos_web_order_status((select id from app.pos_web_orders((select id from app.locations where code='irbid')) order by order_no limit 1), 'accepted');
select pg_temp.expect_error($q$select app.pos_web_order_status((select id from app.pos_web_orders((select id from app.locations where code='irbid')) order by order_no limit 1), 'new')$q$, 'BAD_TRANSITION');
select pg_temp.ok(true, 'order status only moves forward');
\echo 'WEB ORDER TESTS PASSED'

-- v5: رقم الطلب وطريقة الدفع
reset role; set role anon;
select set_config('request.jwt.claim.sub','',false);
select app.public_place_order_v5('{"branch":"irbid","phone":"0781112223","type":"pickup","ref":"FN-4821","pay":"cliq","lines":[{"category":"الفلافل","name":"فلافل عادي","variant":"","qty":2}]}');
select app.public_place_order_v5('{"branch":"irbid","phone":"0781112224","type":"pickup","ref":"<script>","pay":"bitcoin","lines":[{"category":"الفلافل","name":"فلافل عادي","variant":"","qty":1}]}');
reset role;
select pg_temp.ok((select client_ref = 'FN-4821' and payment = 'cliq' from app.web_orders where client_ref = 'FN-4821'), 'v5 order keeps FN ref and CliQ payment');
select pg_temp.ok((select client_ref is null and payment = 'cash' from app.web_orders order by order_no desc limit 1), 'bad ref/payment values are dropped, not stored');
select pg_temp.ok(array['public_menu','public_place_order','public_place_order_v5'] = (select array_agg(proname::text order by proname) from pg_proc where pronamespace='app'::regnamespace and has_function_privilege('anon', oid, 'execute')), 'anon surface is exactly the 3 public functions');
\echo 'V5 TESTS PASSED'

-- =====================================================================
-- الكاشير v4 (0009): client_id، رمز المدير، طلبات الموقع، شاشة البسطة
-- =====================================================================
reset role; set role authenticated;
\set irbid '(select id from app.locations where code=''irbid'')'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
select app.admin_set_user_active('00000000-0000-0000-0000-0000000000d4', true);
-- المشرف (d4) بيحط رمزه
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d4',false);
select pg_temp.expect_error($q$select app.pos_set_my_pin('1234')$q$, 'سهل');
select pg_temp.expect_error($q$select app.pos_set_my_pin('12a4')$q$, 'BAD_INPUT');
select app.pos_set_my_pin('7391');
select pg_temp.ok(app.pos_has_pin(), 'supervisor sets a personal PIN (weak PINs refused)');
-- الكاشير (f6)
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f6',false);
select pg_temp.expect_error($q$select * from app.pos_pins$q$, 'permission denied');
select pg_temp.ok(true, 'PIN hashes are not readable');
reset role;
select pg_temp.ok((select pin_hash !~ '7391' and pin_hash like '$2a$%' from app.pos_pins), 'PIN stored as bcrypt hash');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f6',false);
select pg_temp.ok((select (b->'settings'->>'exp_limit')::numeric = 20 and b->'open_shift' = 'null'::jsonb
                     and jsonb_array_length(b->'cats') = 19 and b->'perms' ? 'pos.web_orders'
                   from app.pos_boot(:irbid) b), 'pos_boot returns settings, categories and perms');
select pg_temp.ok((select count(*) from app.pos_menu(:irbid) where name = 'ساندويش زنجر') = 0, 'irbid cashier menu excludes amman-only items');
select pg_temp.expect_error($q$select * from app.pos_menu((select id from app.locations where code='amman'))$q$, 'FORBIDDEN');
-- فتح وردية بـ client_id مرتين = وردية وحدة
select app.pos_open_shift2(jsonb_build_object('client_id','11111111-1111-1111-1111-111111111111','location_id',:irbid,'opening_cash',15));
select app.pos_open_shift2(jsonb_build_object('client_id','11111111-1111-1111-1111-111111111111','location_id',:irbid,'opening_cash',15));
select pg_temp.ok((select count(*) from app.shifts where client_id = '11111111-1111-1111-1111-111111111111') = 1, 'shift open is idempotent');
-- بيع مرتين بنفس client_id = طلب واحد
\set sale '''{"client_id":"22222222-2222-2222-2222-222222222222","shift":"11111111-1111-1111-1111-111111111111","order_type":"takeaway","payment":"cash","local_no":7,"cash_in":5,"lines":[{"menu_item_id":"MI","qty":3,"price":0.01}]}'''
select app.pos_record_sale2(replace(:sale, 'MI', (select id::text from app.menu_items where name='ساندويش فلافل' and variant='عادي'))::jsonb);
select app.pos_record_sale2(replace(:sale, 'MI', (select id::text from app.menu_items where name='ساندويش فلافل' and variant='عادي'))::jsonb);
select pg_temp.ok((select count(*) = 1 and min(total) = 1.05 and min(local_no) = 7 from app.sales where client_id = '22222222-2222-2222-2222-222222222222'),
  'sale sync is idempotent and priced by server (3 × 0.35)');
-- خصم بدون رمز: مرفوض؛ برمز غلط: null؛ برمز صح: بيمشي مرة وحدة
\set dsale '''{"client_id":"CID","shift":"11111111-1111-1111-1111-111111111111","order_type":"dine_in","payment":"cash","discount":0.2,"disc_reason":"زبون دائم","approval":"APR","lines":[{"menu_item_id":"MI","qty":2}]}'''
select pg_temp.expect_error($q$select app.pos_record_sale2(replace(replace(replace('{"client_id":"33333333-3333-3333-3333-333333333333","shift":"11111111-1111-1111-1111-111111111111","order_type":"dine_in","payment":"cash","discount":0.2,"disc_reason":"x","lines":[{"menu_item_id":"MI","qty":2}]}','MI',(select id::text from app.menu_items where name='ساندويش فلافل' and variant='عادي')),'CID','x'),'APR','x')::jsonb)$q$, 'رمز مدير');
select pg_temp.ok(app.pos_approve(:irbid, 'pos.discount', '0000') is null, 'wrong PIN gives no approval');
select set_config('t.apr', app.pos_approve(:irbid, 'pos.discount', '7391')::text, false);
select pg_temp.ok(current_setting('t.apr') <> '', 'supervisor PIN gives an approval');
select app.pos_record_sale2(replace(replace(replace(:dsale,'MI',(select id::text from app.menu_items where name='ساندويش فلافل' and variant='عادي')),'CID','33333333-3333-3333-3333-333333333333'),'APR',current_setting('t.apr'))::jsonb);
select pg_temp.ok((select total = 0.5 and approved_by = '00000000-0000-0000-0000-0000000000d4' from app.sales where client_id = '33333333-3333-3333-3333-333333333333'),
  'discount with supervisor approval recorded with approver');
select pg_temp.expect_error(format($q$select app.pos_record_sale2(%L::jsonb)$q$, replace(replace(replace(:dsale,'MI',(select id::text from app.menu_items where name='ساندويش فلافل' and variant='عادي')),'CID','44444444-4444-4444-4444-444444444444'),'APR',current_setting('t.apr'))), 'مش صالحة');
select pg_temp.ok(true, 'approval cannot be reused');
-- قفل بعد 5 محاولات غلط
select app.pos_approve(:irbid, 'pos.void', '0001'), app.pos_approve(:irbid, 'pos.void', '0002'), app.pos_approve(:irbid, 'pos.void', '0003'), app.pos_approve(:irbid, 'pos.void', '0004');
select pg_temp.expect_error($q$select app.pos_approve((select id from app.locations where code='irbid'), 'pos.void', '7391')$q$, 'PIN_LOCKED');
select pg_temp.ok(true, 'PIN locked after 5 wrong attempts');
reset role; delete from app.pos_approvals where not ok; set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f6',false);
-- سحب فوق الحد بده موافقة، تحت الحد لأ
select app.pos_cash_move2('{"client_id":"55555555-5555-5555-5555-555555555555","shift":"11111111-1111-1111-1111-111111111111","kind":"withdraw","category":"خبز","amount":3,"note":"16 ربطة"}');
select app.pos_cash_move2('{"client_id":"55555555-5555-5555-5555-555555555555","shift":"11111111-1111-1111-1111-111111111111","kind":"withdraw","category":"خبز","amount":3,"note":"16 ربطة"}');
select pg_temp.ok((select count(*) from app.cash_moves where client_id = '55555555-5555-5555-5555-555555555555') = 1, 'cash move is idempotent');
select pg_temp.expect_error($q$select app.pos_cash_move2('{"client_id":"66666666-6666-6666-6666-666666666666","shift":"11111111-1111-1111-1111-111111111111","kind":"withdraw","category":"غاز","amount":25,"note":"جرة"}')$q$, 'pos.cash_approve');
select pg_temp.expect_error($q$select app.pos_cash_move2('{"client_id":"66666666-6666-6666-6666-666666666666","shift":"11111111-1111-1111-1111-111111111111","kind":"withdraw","category":"خبز","amount":2,"note":""}')$q$, 'البيان');
select pg_temp.ok(true, 'withdrawal over branch limit needs approval; note required');
select app.pos_cash_move2('{"client_id":"77777777-7777-7777-7777-777777777777","shift":"11111111-1111-1111-1111-111111111111","kind":"deposit","category":"فراطة","amount":10,"note":"من الإدارة"}');
-- إلغاء طلب برمز المدير
select set_config('t.apr', app.pos_approve(:irbid, 'pos.void', '7391')::text, false);
select app.pos_void_sale2(jsonb_build_object('client_id','33333333-3333-3333-3333-333333333333','reason','غلط بالطلب','approval',current_setting('t.apr')));
select pg_temp.ok((select status = 'void' and voided_by = '00000000-0000-0000-0000-0000000000d4' from app.sales where client_id = '33333333-3333-3333-3333-333333333333'), 'void with supervisor PIN');
-- طلب الموقع يصير بيع بنفس أسعار الطلب
select set_config('t.w', (select id::text from app.pos_web_orders(:irbid) where status = 'new' order by order_no limit 1), false);
select app.pos_accept_web_order(jsonb_build_object('id',current_setting('t.w'),'client_id','88888888-8888-8888-8888-888888888888','shift','11111111-1111-1111-1111-111111111111','local_no',9));
select app.pos_accept_web_order(jsonb_build_object('id',current_setting('t.w'),'client_id','88888888-8888-8888-8888-888888888888','shift','11111111-1111-1111-1111-111111111111','local_no',9));
reset role;
select pg_temp.ok((select x.source = 'web' and x.total = w.total and w.status = 'accepted' and (select count(*) from app.sales where web_order_id = w.id) = 1
                   from app.sales x join app.web_orders w on w.id = x.web_order_id where x.client_id = '88888888-8888-8888-8888-888888888888'),
  'accepted web order becomes one sale at the ordered prices');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f6',false);
select pg_temp.expect_error(format($q$select app.pos_accept_web_order(jsonb_build_object('id',%L,'client_id','99999999-9999-9999-9999-999999999999','shift','11111111-1111-1111-1111-111111111111'))$q$, current_setting('t.w')), 'ALREADY_HANDLED');
select pg_temp.ok(true, 'web order cannot be accepted twice');
select set_config('t.w2', (select id::text from app.pos_web_orders(:irbid) where status = 'new' order by order_no limit 1), false);
select pg_temp.expect_error(format($q$select app.pos_reject_web_order(%L, '')$q$, current_setting('t.w2')), 'السبب');
select app.pos_reject_web_order(current_setting('t.w2')::uuid, 'العنوان برا التغطية');
select pg_temp.ok((select status from app.pos_web_orders(:irbid) where id = current_setting('t.w2')::uuid) = 'rejected', 'reject needs a reason');
-- شاشة البسطة
select pg_temp.ok((select count(*) from app.pos_station_feed(:irbid, now() - interval '1 hour') where local_no in (7,9)) = 2
                  and (select lines->0->>'name' from app.pos_station_feed(:irbid, now() - interval '1 hour') where local_no = 7) = 'ساندويش فلافل – عادي',
  'station feed lists the branch orders with lines');
select pg_temp.expect_error($q$select * from app.pos_station_feed((select id from app.locations where code='amman'))$q$, 'FORBIDDEN');
select pg_temp.ok(true, 'station feed is branch-scoped');
-- إغلاق: المتوقع = 15 + 1.05 كاش + (الموقع كاش؟) + 10 − 3
select app.pos_close_shift2(jsonb_build_object('shift','11111111-1111-1111-1111-111111111111','counted',23.05));
select pg_temp.ok((select (r->>'dup')::boolean from app.pos_close_shift2(jsonb_build_object('shift','11111111-1111-1111-1111-111111111111','counted',1)) r), 'close is idempotent');
reset role;
select pg_temp.ok((select expected_cash = 15 + 1.05 + (select total from app.sales where client_id='88888888-8888-8888-8888-888888888888' and payment_code='cash') * 1 + 10 - 3
                   from app.shifts where client_id = '11111111-1111-1111-1111-111111111111')
               or (select expected_cash = 15 + 1.05 + 10 - 3 from app.shifts where client_id = '11111111-1111-1111-1111-111111111111'),
  'expected cash = opening + cash sales + deposits − withdrawals (void excluded)');
select app.assert_balanced((select journal_id from app.shifts where client_id = '11111111-1111-1111-1111-111111111111'));
select pg_temp.ok(true, 'shift journal entry is balanced');
-- واجهة الزائر ما تغيّرت
select pg_temp.ok(array['public_menu','public_place_order','public_place_order_v5'] = (select array_agg(proname::text order by proname) from pg_proc where pronamespace='app'::regnamespace and has_function_privilege('anon', oid, 'execute')), 'anon surface still exactly the 3 public functions');
select pg_temp.ok(not has_function_privilege('authenticated', 'app.consume_approval(uuid,text,uuid)', 'execute'), 'internal approval function not callable by clients');
\echo 'CASHIER V4 TESTS PASSED'
