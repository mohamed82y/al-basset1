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

-- ───────────────────────── إضافات: تحديث بيانات المحل + إشعار جهاز جديد ─────────────────────────

-- (1) يسمح للجهاز بتحديث اسم محله وهاتفه فقط (لا يستطيع تعديل تاريخ الانتهاء أو الحالة)
revoke update on app_subscriptions from anon;
grant update (shop_name, phone_number) on app_subscriptions to anon;
drop policy if exists "device update own profile" on app_subscriptions;
create policy "device update own profile" on app_subscriptions for update to anon
  using (device_id = coalesce(current_setting('request.headers', true)::json ->> 'x-device-id', ''))
  with check (device_id = coalesce(current_setting('request.headers', true)::json ->> 'x-device-id', ''));

-- (2) إشعار فوري على هاتفك عند تسجيل جهاز جديد عبر ntfy.sh (مجاني)
--     ثبّت تطبيق ntfy على هاتفك واشترك في الموضوع (topic) الذي تختاره أدناه.
--     اختر اسماً طويلاً عشوائياً يصعب تخمينه، مثل: hisba-9f3k2x7q-owner
create extension if not exists pg_net with schema extensions;

create or replace function public.notify_new_device() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform net.http_post(
    url := 'https://ntfy.sh',
    body := jsonb_build_object(
      'topic', 'OWNER_NTFY_TOPIC',
      'title', 'جهاز جديد في حِسبة',
      'message', coalesce(new.shop_name, '') || ' | ' || coalesce(new.phone_number, '') || ' | ' || new.device_id,
      'priority', 4
    )
  );
  return new;
end $$;

drop trigger if exists trg_notify_new_device on app_subscriptions;
create trigger trg_notify_new_device after insert on app_subscriptions
  for each row execute function public.notify_new_device();
