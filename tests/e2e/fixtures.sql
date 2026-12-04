-- موظفين تجريبيين للاختبار المحلي فقط
insert into auth.users values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000c1'),('00000000-0000-0000-0000-0000000000d1'),('00000000-0000-0000-0000-0000000000e1');
insert into app.profiles(id, full_name, username) values
  ('00000000-0000-0000-0000-0000000000a1','المالك','owner'),
  ('00000000-0000-0000-0000-0000000000c1','سامي الكاشير','sami'),
  ('00000000-0000-0000-0000-0000000000d1','مشرف إربد','super'),
  ('00000000-0000-0000-0000-0000000000e1','شاشة بسطة عمان','bastaamman');
insert into app.user_roles(user_id, role_id) select '00000000-0000-0000-0000-0000000000a1', id from app.roles where key='owner';
insert into app.user_roles(user_id, role_id, location_id) select '00000000-0000-0000-0000-0000000000c1', r.id, l.id from app.roles r, app.locations l where r.key='cashier' and l.code='irbid';
insert into app.user_roles(user_id, role_id, location_id) select '00000000-0000-0000-0000-0000000000d1', r.id, l.id from app.roles r, app.locations l where r.key='supervisor' and l.code='irbid';
insert into app.user_roles(user_id, role_id, location_id) select '00000000-0000-0000-0000-0000000000e1', r.id, l.id from app.roles r, app.locations l where r.key='cashier' and l.code='amman';
insert into app.pos_pins(user_id, pin_hash) values ('00000000-0000-0000-0000-0000000000d1', crypt('7391', gen_salt('bf', 8)));
