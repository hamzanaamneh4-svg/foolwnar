-- بيانات الكاشير v4: صلاحيات، إعدادات الفروع، بنود السحب والإيداع (نفس قائمة كاشير حمزة)
-- ---------- صلاحيات جديدة ----------
insert into app.permissions(key, module, name_ar, sensitive) values
  ('pos.settings', 'pos', 'إعدادات الكاشير للفرع', false),
  ('pos.station',  'pos', 'شاشة البسطة / المطبخ', false)
on conflict (key) do nothing;
insert into app.role_permissions(role_id, permission_key)
  select r.id, k from app.roles r, unnest(array['pos.settings','pos.station']) k where r.key = 'owner'
on conflict do nothing;
insert into app.role_permissions(role_id, permission_key)
  select r.id, k from app.roles r, unnest(array['pos.settings','pos.station']) k where r.key = 'supervisor'
on conflict do nothing;
insert into app.role_permissions(role_id, permission_key)
  select r.id, 'pos.station' from app.roles r where r.key = 'cashier'
on conflict do nothing;


insert into app.pos_settings(location_id) select id from app.locations where kind = 'branch' on conflict do nothing;

insert into app.accounts(code, name, type) values ('4103', 'إيرادات أخرى', 'revenue') on conflict do nothing;
-- البنود القديمة اللي مش بقائمة حمزة بتضل للتاريخ بس بتختفي من الشاشة
update app.expense_categories set active = false where name in ('خبز ومواد خام', 'مصاريف تشغيل');
insert into app.expense_categories(name, kind, account_code, needs_approval, sort) values
  ('أخرى','withdraw','5106',false,1), ('خبز','withdraw','5101',false,2), ('خضار','withdraw','5101',false,3),
  ('بيض','withdraw','5101',false,4), ('لحوم ودجاج','withdraw','5101',false,5), ('بهارات وتموين','withdraw','5101',false,6),
  ('غاز','withdraw','5105',false,7), ('كهرباء وصيانة','withdraw','5103',false,8), ('مواد تنظيف','withdraw','5106',false,9),
  ('تغليف','withdraw','5106',false,10), ('أطعمة موظفين','withdraw','5107',false,11), ('يومية عامل','withdraw','5102',false,12),
  ('سلفة موظف','withdraw','1202',true,13), ('مواصلات وتوصيل','withdraw','5106',false,14), ('مياه','withdraw','5103',false,15),
  ('بيع تنك/كراتين فاضية','deposit','4103',false,1), ('مصاري من الإدارة','deposit','3101',false,2),
  ('فراطة','deposit','3101',false,3), ('أخرى','deposit','4103',false,4)
on conflict (name, kind) do update set sort = excluded.sort, active = true;

