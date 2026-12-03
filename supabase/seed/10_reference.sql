-- المواقع (الفرع الأول = إربد مول، الفرع الثاني = مجمع عمان)
insert into app.locations(code, name, kind, sort) values
  ('wh',      'المستودع',        'warehouse', 1),
  ('irbid',   'فرع إربد مول',     'branch',    2),
  ('amman',   'فرع مجمع عمان',    'branch',    3),
  ('kitchen', 'المشغل المركزي',   'kitchen',   4);

insert into app.units(name) values
  ('كرتونة'),('كغ'),('كيس'),('جرة'),('حبة'),('ربطة'),('علبة'),('سطل'),('تنكة'),('لتر'),('باكيت'),('طبق'),('رول');

insert into app.categories(name) values
  ('خضار'),('لحوم'),('مجمدات'),('مواد خام'),('بهارات'),('خبز'),('ألبان وأجبان'),
  ('مشروبات'),('تغليف'),('تنظيف'),('تشغيل'),('قرطاسية');

insert into app.suppliers(name) values ('أبو نشات الرفاعي'), ('حجاوي');

insert into app.hr_sections(name) values
  ('معلم مشغل'),('معلم تحضير'),('معلم بسطة'),('معلم صاج'),('معلم صاج فلافل'),('فلافل'),
  ('كاشير'),('عمال خدمة'),('خدمة'),('عامل مياومة'),('إدارة');

-- ---------- كتالوج الصلاحيات ----------
insert into app.permissions(key, module, name_ar, sensitive) values
  ('admin.owner',            'admin',     'صلاحيات المالك الكاملة', true),
  ('admin.users.manage',     'admin',     'إدارة المستخدمين وتعيين الأدوار', true),
  ('admin.roles.manage',     'admin',     'إنشاء الأدوار وتعديل صلاحياتها', true),
  ('admin.locations.manage', 'admin',     'إدارة الفروع والمواقع', false),
  ('admin.audit.view',       'admin',     'عرض سجل التدقيق', true),
  ('inventory.view',         'inventory', 'عرض الأرصدة والحركات', false),
  ('inventory.cost.view',    'inventory', 'عرض الأسعار والقيم', true),
  ('inventory.receive',      'inventory', 'استلام من مورد / مرتجع للمورد', false),
  ('inventory.transfer',     'inventory', 'صرف وتحويل بين المواقع', false),
  ('inventory.waste',        'inventory', 'تسجيل تالف', false),
  ('inventory.count',        'inventory', 'جرد', false),
  ('inventory.items.manage', 'inventory', 'إدارة الأصناف والموردين', false),
  ('inventory.reverse',      'inventory', 'إلغاء سند بسند عكسي', true),
  ('inventory.backdate',     'inventory', 'تسجيل حركة بتاريخ سابق', true),
  ('inventory.allow_negative','inventory','السماح برصيد سالب', true),
  ('inventory.lock_period',  'inventory', 'إقفال فترة بعد الجرد', true),
  ('hr.employees.view',      'hr',        'عرض الموظفين', false),
  ('hr.employees.edit',      'hr',        'إضافة/تعديل الموظفين', false),
  ('hr.pii.view',            'hr',        'عرض الرقم الوطني والهاتف والعنوان', true),
  ('hr.pii.edit',            'hr',        'تعديل البيانات الشخصية', true),
  ('hr.salary.view',         'hr',        'عرض الرواتب والتقرير الشهري', true),
  ('hr.salary.edit',         'hr',        'تعديل الرواتب والسلف والخصومات', true),
  ('hr.records.view',        'hr',        'عرض سجل الحضور والإنذارات', false),
  ('hr.records.edit',        'hr',        'إضافة سجل حضور/إنذار/تقييم', false),
  ('hr.applicants.view',     'hr',        'عرض المتقدمين', true),
  ('hr.applicants.edit',     'hr',        'تقييم المتقدمين وتغيير المرحلة', false);

-- ---------- الأدوار الافتراضية (يعدّلها المالك من اللوحة) ----------
insert into app.roles(key, name_ar, is_system) values
  ('owner',      'المالك',          true),
  ('manager',    'مدير عام',        false),
  ('hr',         'موارد بشرية',     false),
  ('finance',    'مالية',           false),
  ('storekeeper','أمين مستودع',     false),
  ('supervisor', 'مشرف فرع',        false),
  ('viewer',     'مشاهد',           false);

-- المالك: كل شيء
insert into app.role_permissions(role_id, permission_key)
  select r.id, p.key from app.roles r cross join app.permissions p where r.key = 'owner';

insert into app.role_permissions(role_id, permission_key)
  select r.id, x from app.roles r, unnest(case r.key
    when 'manager'     then array['admin.locations.manage','inventory.view','inventory.cost.view','inventory.receive',
                                  'inventory.transfer','inventory.waste','inventory.count','inventory.items.manage',
                                  'hr.employees.view','hr.employees.edit','hr.records.view','hr.records.edit',
                                  'hr.applicants.view','hr.applicants.edit']
    when 'hr'          then array['hr.employees.view','hr.employees.edit','hr.pii.view','hr.pii.edit',
                                  'hr.records.view','hr.records.edit','hr.applicants.view','hr.applicants.edit']
    when 'finance'     then array['inventory.view','inventory.cost.view','hr.employees.view','hr.salary.view',
                                  'hr.salary.edit','hr.records.view']
    when 'storekeeper' then array['inventory.view','inventory.receive','inventory.transfer','inventory.waste','inventory.count']
    when 'supervisor'  then array['inventory.view','inventory.transfer','inventory.waste','inventory.count',
                                  'hr.employees.view','hr.records.view','hr.records.edit']
    when 'viewer'      then array['inventory.view']
  end) as x
  where r.key <> 'owner';
