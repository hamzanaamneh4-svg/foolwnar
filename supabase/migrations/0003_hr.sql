-- =====================================================================
-- شؤون الموظفين: الموظفون، المتقدمون (Linktree)، السجل
-- الحقول الحساسة مشفرة داخل القاعدة (AES عبر pgcrypto) بمفتاح في Supabase Vault.
-- لا قراءة ولا كتابة مباشرة: كل شيء عبر دوال تفحص الصلاحية وتفك التشفير
-- فقط للحقول المسموحة للمستخدم.
-- =====================================================================

-- المفتاح من Vault (لا يُخزَّن في الكود ولا في الجداول)
create or replace function app.pii_key() returns text
language plpgsql stable security definer set search_path = app, pg_temp as $$
declare k text;
begin
  select decrypted_secret into k from vault.decrypted_secrets where name = 'pii_key';
  if k is null or length(k) < 32 then raise exception 'PII_KEY_MISSING'; end if;
  return k;
end $$;
revoke all on function app.pii_key() from public;

create or replace function app.enc(t text) returns bytea
language sql volatile security definer set search_path = app, extensions, public, pg_temp as $$
  select case when t is null or t = '' then null
              else pgp_sym_encrypt(t, app.pii_key(), 'cipher-algo=aes256') end
$$;
create or replace function app.dec(b bytea) returns text
language sql stable security definer set search_path = app, extensions, public, pg_temp as $$
  select case when b is null then null else pgp_sym_decrypt(b, app.pii_key()) end
$$;
-- بصمة للبحث/منع التكرار بدون كشف القيمة (HMAC)
create or replace function app.blind(t text) returns text
language sql stable security definer set search_path = app, extensions, public, pg_temp as $$
  select case when t is null or t = '' then null
              else encode(hmac(regexp_replace(t, '\D', '', 'g'), app.pii_key(), 'sha256'), 'hex') end
$$;
revoke all on function app.enc(text), app.dec(bytea), app.blind(text) from public;

create table app.hr_sections (
  id    smallint generated always as identity primary key,
  name  text not null unique
);

create table app.employees (
  id               uuid primary key default gen_random_uuid(),
  full_name        text not null check (length(full_name) between 1 and 80),
  location_id      uuid references app.locations(id),
  section_id       smallint references app.hr_sections(id),
  status           text not null default 'probation' check (status in ('probation','confirmed','suspended','resigned')),
  start_date       date,
  shift            text check (length(shift) <= 60),
  uniform          text check (length(uniform) <= 60),
  notes            text check (length(notes) <= 2000),
  docs             jsonb not null default '{}'::jsonb,
  -- مشفّر
  phone_enc        bytea,
  phone_blind      text,
  national_id_enc  bytea,
  address_enc      bytea,
  emergency_enc    bytea,
  salary_enc       bytea,
  profile_id       uuid references app.profiles(id),     -- إذا الموظف عنده حساب بالنظام
  legacy_id        text unique,                            -- المعرّف من النظام القديم
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

create table app.applicants (
  id               uuid primary key default gen_random_uuid(),
  source           text not null default 'manual' check (source in ('linktree','manual','website')),
  full_name        text not null check (length(full_name) between 1 and 80),
  phone_enc        bytea,
  phone_blind      text,
  email_enc        bytea,
  birth_date       date,
  nationality      text, area text, education text, experience text, last_job text,
  expected_salary  text, job text,
  stage            text not null default 'new' check (stage in ('new','interview','trial','accepted','reserve','rejected')),
  scores           jsonb not null default '{}'::jsonb,
  hidden           boolean not null default false,
  employee_id      uuid references app.employees(id),
  location_id      uuid references app.locations(id),
  notes            text check (length(notes) <= 2000),
  applied_at       timestamptz,
  purge_after      date,          -- سياسة الاحتفاظ (قانون حماية البيانات)
  legacy_id        text unique,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create unique index applicants_phone_blind_uniq on app.applicants (phone_blind) where source = 'linktree';

create table app.hr_records (
  id          uuid primary key default gen_random_uuid(),
  employee_id uuid not null references app.employees(id),
  type        text not null check (type in ('absence','late','leave','sick','advance','deduction','bonus','warning','evaluation')),
  date        date not null,
  amount      numeric(10,3) check (amount >= 0),
  minutes     int check (minutes between 0 and 1440),
  level       text,
  scores      jsonb,
  note        text check (length(note) <= 1000),
  voided      boolean not null default false,   -- حذف ناعم
  created_by  uuid references app.profiles(id),
  created_at  timestamptz not null default now(),
  check ((type in ('advance','deduction','bonus')) = (amount is not null))
);
create index hr_records_emp_date on app.hr_records (employee_id, date);

create trigger t_audit after insert or update or delete on app.employees  for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.applicants for each row execute function app.audit_trigger();
create trigger t_audit after insert or update or delete on app.hr_records for each row execute function app.audit_trigger();
create trigger t_touch before update on app.employees  for each row execute function app.touch_updated_at();
create trigger t_touch before update on app.applicants for each row execute function app.touch_updated_at();
create trigger t_no_delete before delete on app.hr_records for each row execute function app.deny_change();

-- ---------- قراءة الموظفين: كل حقل حساس حسب صلاحيته ----------
create or replace function app.hr_list_employees() returns table (
  id uuid, full_name text, location_id uuid, section_id smallint, status text, start_date date,
  shift text, uniform text, notes text, docs jsonb,
  phone text, national_id text, address text, emergency text, salary numeric
)
language plpgsql stable security definer set search_path = app, pg_temp as $$
declare
  can_pii    boolean := app.has_perm('hr.pii.view');
  can_salary boolean := app.has_perm('hr.salary.view');
  can_all    boolean := app.has_perm('hr.employees.view', null) and exists (
                 select 1 from app.user_roles ur join app.role_permissions rp on rp.role_id = ur.role_id
                 where ur.user_id = auth.uid() and rp.permission_key = 'hr.employees.view' and ur.location_id is null);
begin
  if not app.has_perm('hr.employees.view') then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  return query
    select e.id, e.full_name, e.location_id, e.section_id, e.status, e.start_date,
           e.shift, e.uniform, e.notes, e.docs,
           case when can_pii then app.dec(e.phone_enc) end,
           case when can_pii then app.dec(e.national_id_enc) end,
           case when can_pii then app.dec(e.address_enc) end,
           case when can_pii then app.dec(e.emergency_enc) end,
           case when can_salary then app.dec(e.salary_enc)::numeric end
    from app.employees e
    where can_all or app.has_perm('hr.employees.view', e.location_id);
end $$;

-- ---------- حفظ موظف (إضافة/تعديل) ----------
create or replace function app.hr_save_employee(p jsonb) returns uuid
language plpgsql security definer set search_path = app, pg_temp as $$
declare v_id uuid := nullif(p->>'id','')::uuid; v_loc uuid := nullif(p->>'location_id','')::uuid;
begin
  perform app.require_perm('hr.employees.edit', v_loc);
  if (p ? 'salary') then perform app.require_perm('hr.salary.edit'); end if;
  if (p ? 'national_id' or p ? 'phone' or p ? 'address' or p ? 'emergency') then perform app.require_perm('hr.pii.edit'); end if;
  if (p->>'salary') is not null and ((p->>'salary')::numeric < 0 or (p->>'salary')::numeric > 100000) then
    raise exception 'BAD_INPUT: salary';
  end if;

  if v_id is null then
    insert into app.employees(full_name, location_id, section_id, status, start_date, shift, uniform, notes, docs,
                              phone_enc, phone_blind, national_id_enc, address_enc, emergency_enc, salary_enc)
    values (btrim(p->>'full_name'), v_loc, nullif(p->>'section_id','')::smallint,
            coalesce(p->>'status','probation'), nullif(p->>'start_date','')::date,
            p->>'shift', p->>'uniform', p->>'notes', coalesce(p->'docs','{}'::jsonb),
            app.enc(p->>'phone'), app.blind(p->>'phone'), app.enc(p->>'national_id'),
            app.enc(p->>'address'), app.enc(p->>'emergency'), app.enc(p->>'salary'))
    returning id into v_id;
  else
    -- تعديل موظف بموقع آخر يحتاج صلاحية على موقعه الحالي أيضاً
    perform app.require_perm('hr.employees.edit', (select location_id from app.employees where id = v_id));
    update app.employees set
      full_name   = coalesce(btrim(p->>'full_name'), full_name),
      location_id = case when p ? 'location_id' then v_loc else location_id end,
      section_id  = case when p ? 'section_id' then nullif(p->>'section_id','')::smallint else section_id end,
      status      = coalesce(p->>'status', status),
      start_date  = case when p ? 'start_date' then nullif(p->>'start_date','')::date else start_date end,
      shift       = case when p ? 'shift' then p->>'shift' else shift end,
      uniform     = case when p ? 'uniform' then p->>'uniform' else uniform end,
      notes       = case when p ? 'notes' then p->>'notes' else notes end,
      docs        = coalesce(p->'docs', docs),
      phone_enc   = case when p ? 'phone' then app.enc(p->>'phone') else phone_enc end,
      phone_blind = case when p ? 'phone' then app.blind(p->>'phone') else phone_blind end,
      national_id_enc = case when p ? 'national_id' then app.enc(p->>'national_id') else national_id_enc end,
      address_enc = case when p ? 'address' then app.enc(p->>'address') else address_enc end,
      emergency_enc = case when p ? 'emergency' then app.enc(p->>'emergency') else emergency_enc end,
      salary_enc  = case when p ? 'salary' then app.enc(p->>'salary') else salary_enc end
    where id = v_id;
    if not found then raise exception 'NOT_FOUND'; end if;
  end if;
  return v_id;
end $$;

-- ---------- تقرير الرواتب الشهري (كان على الواجهة، صار على الخادم) ----------
create or replace function app.hr_month_report(p_month date) returns table (
  employee_id uuid, full_name text, salary numeric, advances numeric, deductions numeric,
  bonuses numeric, net numeric, absences int, lates int, warnings int, avg_eval numeric
)
language plpgsql stable security definer set search_path = app, pg_temp as $$
declare m0 date := date_trunc('month', p_month)::date; m1 date := (date_trunc('month', p_month) + interval '1 month')::date;
begin
  perform app.require_perm('hr.salary.view');
  return query
    select e.id, e.full_name, s.salary,
      coalesce(sum(r.amount) filter (where r.type = 'advance'), 0),
      coalesce(sum(r.amount) filter (where r.type = 'deduction'), 0),
      coalesce(sum(r.amount) filter (where r.type = 'bonus'), 0),
      coalesce(s.salary,0) - coalesce(sum(r.amount) filter (where r.type in ('advance','deduction')), 0)
                           + coalesce(sum(r.amount) filter (where r.type = 'bonus'), 0),
      (count(*) filter (where r.type = 'absence'))::int,
      (count(*) filter (where r.type = 'late'))::int,
      (count(*) filter (where r.type = 'warning'))::int,
      round(avg((select avg(v::numeric) from jsonb_each_text(r.scores) as x(k, v))) filter (where r.type = 'evaluation'), 2)
    from app.employees e
    cross join lateral (select app.dec(e.salary_enc)::numeric as salary) s
    left join app.hr_records r on r.employee_id = e.id and not r.voided and r.date >= m0 and r.date < m1
    where e.status <> 'resigned'
    group by e.id, e.full_name, s.salary
    order by e.full_name;
end $$;
