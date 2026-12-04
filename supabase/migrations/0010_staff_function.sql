-- دالة حسابات الموظفين (Edge, service_role): أقل صلاحيات بتحتاجها بس
grant usage on schema app to service_role;
grant select on app.roles to service_role;
grant select, insert on app.user_roles to service_role;
grant select, insert on app.profiles to service_role;
grant insert on app.audit_log to service_role;
