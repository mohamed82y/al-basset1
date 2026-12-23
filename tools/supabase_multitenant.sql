-- ═══════════════════════════════════════════════════════════════════════════
--  حِسبة — نظام تعدد المشتركين (Multi-Tenant)
--  شغّل هذا الملف كاملاً مرة واحدة في Supabase → SQL Editor
--  قبل التشغيل استبدل كل OWNER_EMAIL (Find & Replace) ببريدك (بريد حساب المالك).
--  يُفضّل أخذ نسخة احتياطية من الجدولين قبل التشغيل.
-- ═══════════════════════════════════════════════════════════════════════════

-- (0) دالة تحدد هل المستخدم الحالي هو المالك (غيّر البريد هنا)
create or replace function public.is_owner() returns boolean
language sql stable as $$
  select coalesce(auth.jwt() ->> 'email', '') = any (array['OWNER_EMAIL']);
$$;
grant execute on function public.is_owner() to anon, authenticated;

-- (1) shop_data: صف لكل مشترك (user_id)
alter table shop_data add column if not exists user_id uuid references auth.users(id) on delete cascade;
create unique index if not exists shop_data_user_uq on shop_data (user_id);
create sequence if not exists shop_data_id_seq start 1000;
alter table shop_data alter column id set default nextval('shop_data_id_seq');

-- ترحيل بياناتك القديمة (الصف رقم 1) إلى حساب المالك
update shop_data
   set user_id = (select id from auth.users where email = 'OWNER_EMAIL' limit 1)
 where id = 1 and user_id is null;

alter table shop_data enable row level security;
do $$
declare r record;
begin
  for r in select policyname from pg_policies where schemaname = 'public' and tablename = 'shop_data' loop
    execute format('drop policy %I on shop_data', r.policyname);
  end loop;
end $$;

-- كل مشترك يرى ويعدّل صفّه فقط
create policy "tenant select" on shop_data for select to authenticated using (user_id = auth.uid());
create policy "tenant insert" on shop_data for insert to authenticated with check (user_id = auth.uid());
create policy "tenant update" on shop_data for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
revoke all on shop_data from anon;
grant select, insert, update on shop_data to authenticated;
grant usage, select on sequence shop_data_id_seq to authenticated;

-- (2) app_subscriptions: اشتراك لكل حساب بالإضافة إلى اشتراكات الأجهزة القديمة
alter table app_subscriptions alter column device_id drop not null;
alter table app_subscriptions add column if not exists user_id uuid references auth.users(id) on delete cascade;
alter table app_subscriptions add column if not exists email text;
create unique index if not exists app_subscriptions_user_uq on app_subscriptions (user_id);
alter table app_subscriptions add column if not exists expires_at timestamptz generated always as (subscription_end) stored;

-- المشترك يقرأ اشتراكه فقط (القراءة فقط — لا يستطيع تمديده)
drop policy if exists "user read own sub" on app_subscriptions;
create policy "user read own sub" on app_subscriptions for select to authenticated using (user_id = auth.uid());

-- المالك يدير الكل
drop policy if exists "owner all" on app_subscriptions;
create policy "owner all" on app_subscriptions for all to authenticated
  using (public.is_owner()) with check (public.is_owner());

-- المالك يقرأ بيانات أي مشترك (اختياري للوحة المالك)
drop policy if exists "owner read shop" on shop_data;
create policy "owner read shop" on shop_data for select to authenticated using (public.is_owner());

-- (3) عند إنشاء حساب جديد: تجربة مجانية 14 يوماً من السيرفر (لا يمكن للعميل التلاعب بها)
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.app_subscriptions (user_id, email, trial_start, subscription_end, plan_type, is_active)
  values (new.id, new.email, now(), now() + interval '14 days', 'trial', true)
  on conflict (user_id) do nothing;
  return new;
end $$;

drop trigger if exists trg_new_user_trial on auth.users;
create trigger trg_new_user_trial after insert on auth.users
  for each row execute function public.handle_new_user();

-- حسابات موجودة سابقاً بدون اشتراك: تجربة 14 يوماً من الآن (المالك: مدى الحياة)
insert into app_subscriptions (user_id, email, trial_start, subscription_end, plan_type, is_active)
select u.id, u.email, now(),
       case when u.email = 'OWNER_EMAIL' then '2099-12-31T00:00:00Z'::timestamptz else now() + interval '14 days' end,
       case when u.email = 'OWNER_EMAIL' then 'lifetime' else 'trial' end, true
  from auth.users u
 where not exists (select 1 from app_subscriptions s where s.user_id = u.id);

-- (4) إشعار "جهاز جديد" يخص صفوف الأجهزة فقط
drop trigger if exists trg_notify_new_device on app_subscriptions;
create trigger trg_notify_new_device after insert on app_subscriptions
  for each row when (new.device_id is not null) execute function public.notify_new_device();

grant select on app_subscriptions to authenticated;
