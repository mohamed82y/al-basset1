-- سياسات الأمان لجدول الاشتراكات (شغّله مرة واحدة في Supabase → SQL Editor)
-- غيّر OWNER_EMAIL إلى بريدك (نفس حساب لوحة المالك) قبل التشغيل.

alter table app_subscriptions enable row level security;
create unique index if not exists app_subscriptions_device_uq on app_subscriptions (device_id);

-- قيم افتراضية من السيرفر (اختياري، التطبيق يرسلها أيضاً)
alter table app_subscriptions alter column trial_start set default now();
alter table app_subscriptions alter column is_active set default true;

-- التطبيق (anon): يقرأ صف جهازه فقط (المعرّف يُرسل في ترويسة x-device-id)
drop policy if exists "device read own" on app_subscriptions;
create policy "device read own" on app_subscriptions for select to anon
  using (device_id = coalesce(current_setting('request.headers', true)::json ->> 'x-device-id', ''));

-- التطبيق (anon): يسجّل جهازه فقط، بتجربة لا تتجاوز 31 يوماً وفعّالة
drop policy if exists "device register" on app_subscriptions;
create policy "device register" on app_subscriptions for insert to anon
  with check (
    device_id = coalesce(current_setting('request.headers', true)::json ->> 'x-device-id', '')
    and is_active = true
    and plan_type = 'trial'
    and subscription_end <= now() + interval '31 days'
  );

-- المالك (مسجّل الدخول ببريده) يقرأ ويعدّل الكل
drop policy if exists "owner all" on app_subscriptions;
create policy "owner all" on app_subscriptions for all to authenticated
  using (auth.jwt() ->> 'email' = 'OWNER_EMAIL')
  with check (auth.jwt() ->> 'email' = 'OWNER_EMAIL');

grant select, insert on app_subscriptions to anon;
grant select, insert, update, delete on app_subscriptions to authenticated;
grant execute on function get_server_time() to anon, authenticated;
