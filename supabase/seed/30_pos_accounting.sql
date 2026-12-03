-- دليل الحسابات (من ورقة «دليل الحسابات» الحالية؛ يراجعه المالك/المحاسب من اللوحة)
insert into app.accounts(code, name, type) values
  ('1101','الصندوق','asset'), ('1102','البنك (فيزا وكليك)','asset'), ('1201','ذمم تطبيقات التوصيل','asset'),
  ('1202','ذمم الموظفين (سلف)','asset'), ('1301','المخزون','asset'), ('1401','الأصول الثابتة','asset'),
  ('2101','الموردون','liability'), ('2102','رواتب مستحقة','liability'),
  ('3101','رأس المال','equity'), ('3201','الأرباح المحتجزة','equity'),
  ('4101','مبيعات الأكل','revenue'), ('4102','مبيعات التطبيقات','revenue'),
  ('5101','الخبز والمواد الخام','expense'), ('5102','الرواتب','expense'), ('5103','الكهرباء والمياه','expense'),
  ('5105','الغاز','expense'), ('5106','مصاريف تشغيل','expense'), ('5107','أطعمة الموظفين','expense'),
  ('5108','عمولات التطبيقات','expense'), ('5199','فروقات الصندوق','expense');

insert into app.payment_methods(code, name, kind, account_code) values
  ('cash','كاش','cash','1101'), ('visa','فيزا','bank','1102'), ('click','كليك','bank','1102'),
  ('talabat','طلبات','app','1201'), ('careem','كريم','app','1201'), ('maestro','مايسترو','app','1201'),
  ('ashyai','أشيائي','app','1201');

insert into app.expense_categories(name, kind, account_code, needs_approval) values
  ('خضار','withdraw','5101',false), ('خبز ومواد خام','withdraw','5101',false), ('غاز','withdraw','5105',false),
  ('أطعمة موظفين','withdraw','5107',false), ('مصاريف تشغيل','withdraw','5106',false),
  ('سلفة موظف','withdraw','1202',true), ('مصاري من الإدارة','deposit','3101',false);

insert into app.permissions(key, module, name_ar, sensitive) values
  ('pos.sell',            'pos',        'البيع وفتح/إغلاق ورديته', false),
  ('pos.discount',        'pos',        'إعطاء خصم', false),
  ('pos.void',            'pos',        'إلغاء طلب', true),
  ('pos.cash_move',       'pos',        'سحب/إيداع من الصندوق', false),
  ('pos.cash_approve',    'pos',        'الموافقة على السلف والسحوبات الخاصة', true),
  ('pos.shift.close_any', 'pos',        'إغلاق وردية موظف آخر', true),
  ('pos.reports.view',    'pos',        'تقارير المبيعات والورديات', false),
  ('menu.manage',         'menu',       'تعديل المنيو والأسعار والوصفات', false),
  ('accounting.view',     'accounting', 'عرض القيود وميزان المراجعة', true),
  ('accounting.post',     'accounting', 'قيود يدوية وتعديل دليل الحسابات', true);

insert into app.role_permissions(role_id, permission_key)
  select r.id, p.key from app.roles r, app.permissions p
  where r.key = 'owner' and p.module in ('pos','menu','accounting');

insert into app.roles(key, name_ar) values ('cashier', 'كاشير');
insert into app.role_permissions(role_id, permission_key)
  select r.id, x from app.roles r, unnest(case r.key
    when 'cashier'    then array['pos.sell','pos.cash_move']
    when 'supervisor' then array['pos.sell','pos.discount','pos.void','pos.cash_move','pos.cash_approve','pos.shift.close_any','pos.reports.view']
    when 'manager'    then array['pos.reports.view','menu.manage']
    when 'finance'    then array['pos.reports.view','accounting.view','accounting.post']
  end) as x
  where r.key in ('cashier','supervisor','manager','finance');
