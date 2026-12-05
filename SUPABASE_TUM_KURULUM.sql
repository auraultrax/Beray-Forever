-- ====================================================================
-- CONSOLIDATED SETUP: Forever on one Supabase project
-- Back up the project before applying this file in Supabase SQL Editor.
-- Ordered migration bundle for a Supabase-only deployment.
-- Then deploy username-login and username-available.
-- ====================================================================

-- Forever base schema for a new Supabase project.
-- Run this BEFORE supabase_aura_restriction_consent_setup.sql and supabase_aura_signup_setup.sql.
-- Uses the same JSONB document shape expected by supabase-bridge.js.

create extension if not exists pgcrypto;

create or replace function public.aurax_base_touch_updated_at()
returns trigger language plpgsql set search_path = public as $$
begin
  new.updated_at := now();
  if new.created_at is null then new.created_at := now(); end if;
  return new;
end;
$$;

-- All Forever application documents use the same {id, data} structure.
do $$
declare t text;
begin
  foreach t in array array[
    'users','account_links','posts','rooms','statuses','notifications','reports','announcements','votes',
    'restrictions','restriction_codes','banned_users','banned_ips','banned_devices','banned_emails',
    'push_tokens','ad_impressions','room_messages','comments','likes','follows','messages','direct_messages',
    'room_members','room_drawings','stories','story_likes','story_views','user_settings','blocks','reactions'
  ] loop
    execute format('create table if not exists public.%I (id text primary key, data jsonb not null default ''{}''::jsonb, created_at timestamptz not null default now(), updated_at timestamptz not null default now())', t);
    execute format('alter table public.%I add column if not exists data jsonb not null default ''{}''::jsonb', t);
    execute format('alter table public.%I add column if not exists created_at timestamptz not null default now()', t);
    execute format('alter table public.%I add column if not exists updated_at timestamptz not null default now()', t);
    execute format('drop trigger if exists %I on public.%I', 'aurax_touch_' || t, t);
    execute format('create trigger %I before insert or update on public.%I for each row execute function public.aurax_base_touch_updated_at()', 'aurax_touch_' || t, t);
    execute format('alter table public.%I enable row level security', t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
  end loop;
end $$;

create or replace function public.aurax_base_is_admin(p_uid uuid default auth.uid())
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.users u
    where u.data ->> 'authUid' = p_uid::text
      and lower(coalesce(u.data ->> 'role','')) = 'admin'
  );
$$;

create or replace function public.aurax_base_current_username(p_uid uuid default auth.uid())
returns text
language sql stable security definer set search_path = public
as $$
  select coalesce(
    (select l.data ->> 'username' from public.account_links l where l.id = p_uid::text limit 1),
    (select u.id from public.users u where u.data ->> 'authUid' = p_uid::text limit 1)
  );
$$;

-- Compatibility names used by the existing Forever SQL policies and UI.
create or replace function public.aurax_current_username()
returns text language sql stable security definer set search_path = public
as $$ select public.aurax_base_current_username(auth.uid()); $$;
revoke all on function public.aurax_current_username() from public, anon;
grant execute on function public.aurax_current_username() to authenticated, service_role;

create or replace function public.aurax_network_banned(p_ip_hash text default '', p_device_hash text default '')
returns boolean language sql stable security definer set search_path = public
as $$
  select
    (nullif(p_ip_hash,'') is not null and exists (
      select 1 from public.banned_ips b
      where b.id = p_ip_hash or b.data ->> 'ipHash' = p_ip_hash or b.data ->> 'hash' = p_ip_hash
    ))
    or (nullif(p_device_hash,'') is not null and exists (
      select 1 from public.banned_devices b
      where b.id = p_device_hash or b.data ->> 'deviceHash' = p_device_hash or b.data ->> 'hash' = p_device_hash
    ));
$$;
revoke all on function public.aurax_network_banned(text,text) from public, anon;
grant execute on function public.aurax_network_banned(text,text) to authenticated, service_role;

do $$
begin
  begin
    drop function if exists public.aurax_is_admin(uuid);
  exception when dependent_objects_still_exist then
    null;
  end;
end $$;
create or replace function public.aurax_is_admin()
returns boolean language sql stable security definer set search_path = public
as $$ select public.aurax_base_is_admin(auth.uid()); $$;
revoke all on function public.aurax_is_admin() from public, anon;
grant execute on function public.aurax_is_admin() to authenticated, service_role;

create or replace function public.aurax_base_owns_data(p_data jsonb, p_id text default null)
returns boolean
language sql stable security definer set search_path = public
as $$
  select public.aurax_base_is_admin(auth.uid())
    or coalesce(p_data ->> 'authUid','') = auth.uid()::text
    or coalesce(p_data ->> 'uid','') = auth.uid()::text
    or coalesce(p_data ->> 'userId','') = auth.uid()::text
    or coalesce(p_data ->> 'ownerId','') = auth.uid()::text
    or coalesce(p_data ->> 'createdByUid','') = auth.uid()::text
    or coalesce(p_data ->> 'senderId','') = auth.uid()::text
    or coalesce(p_data ->> 'recipientId','') = auth.uid()::text
    or (public.aurax_base_current_username(auth.uid()) is not null and (
      coalesce(p_data ->> 'username','') = public.aurax_base_current_username(auth.uid())
      or coalesce(p_data ->> 'owner','') = public.aurax_base_current_username(auth.uid())
      or coalesce(p_data ->> 'createdBy','') = public.aurax_base_current_username(auth.uid())
      or coalesce(p_data ->> 'author','') = public.aurax_base_current_username(auth.uid())
      or coalesce(p_data ->> 'sender','') = public.aurax_base_current_username(auth.uid())
      or coalesce(p_data ->> 'recipient','') = public.aurax_base_current_username(auth.uid())
      or coalesce(p_data ->> 'user','') = public.aurax_base_current_username(auth.uid())
      or coalesce(p_id,'') = public.aurax_base_current_username(auth.uid())
    ));
$$;

-- users: a user may read their own full profile; admins can read all profiles.
drop policy if exists aurax_users_select_self_admin on public.users;
create policy aurax_users_select_self_admin on public.users for select to authenticated
  using (data ->> 'authUid' = auth.uid()::text or public.aurax_base_is_admin(auth.uid()));
drop policy if exists aurax_users_insert_self_admin on public.users;
create policy aurax_users_insert_self_admin on public.users for insert to authenticated
  with check ((data ->> 'authUid' = auth.uid()::text) or public.aurax_base_is_admin(auth.uid()));
drop policy if exists aurax_users_update_self_admin on public.users;
create policy aurax_users_update_self_admin on public.users for update to authenticated
  using (data ->> 'authUid' = auth.uid()::text or public.aurax_base_is_admin(auth.uid()))
  with check ((data ->> 'authUid' = auth.uid()::text) or public.aurax_base_is_admin(auth.uid()));
drop policy if exists aurax_users_delete_self_admin on public.users;
create policy aurax_users_delete_self_admin on public.users for delete to authenticated
  using (data ->> 'authUid' = auth.uid()::text or public.aurax_base_is_admin(auth.uid()));

-- account_links are private account-to-provider mappings.
drop policy if exists aurax_account_links_select_owner on public.account_links;
create policy aurax_account_links_select_owner on public.account_links for select to authenticated
  using (id = auth.uid()::text or public.aurax_base_is_admin(auth.uid()));
drop policy if exists aurax_account_links_insert_owner on public.account_links;
create policy aurax_account_links_insert_owner on public.account_links for insert to authenticated
  with check (id = auth.uid()::text or public.aurax_base_is_admin(auth.uid()));
drop policy if exists aurax_account_links_update_owner on public.account_links;
create policy aurax_account_links_update_owner on public.account_links for update to authenticated
  using (id = auth.uid()::text or public.aurax_base_is_admin(auth.uid()))
  with check (id = auth.uid()::text or public.aurax_base_is_admin(auth.uid()));
drop policy if exists aurax_account_links_delete_owner on public.account_links;
create policy aurax_account_links_delete_owner on public.account_links for delete to authenticated
  using (id = auth.uid()::text or public.aurax_base_is_admin(auth.uid()));

-- Authenticated users may see ordinary social content; writes must match the session owner or admin.
do $$
declare t text;
begin
  foreach t in array array['posts','rooms','statuses','notifications','reports','announcements','votes','push_tokens','ad_impressions','room_messages','comments','likes','follows','messages','direct_messages','room_members','room_drawings','stories','story_likes','story_views','user_settings','blocks','reactions'] loop
    execute format('drop policy if exists %I on public.%I', 'aurax_'||t||'_select_auth', t);
    execute format('create policy %I on public.%I for select to authenticated using (true)', 'aurax_'||t||'_select_auth', t);
    execute format('drop policy if exists %I on public.%I', 'aurax_'||t||'_insert_owner', t);
    execute format('create policy %I on public.%I for insert to authenticated with check (public.aurax_base_owns_data(data, id::text))', 'aurax_'||t||'_insert_owner', t);
    execute format('drop policy if exists %I on public.%I', 'aurax_'||t||'_update_owner', t);
    execute format('create policy %I on public.%I for update to authenticated using (public.aurax_base_owns_data(data, id::text)) with check (public.aurax_base_owns_data(data, id::text))', 'aurax_'||t||'_update_owner', t);
    execute format('drop policy if exists %I on public.%I', 'aurax_'||t||'_delete_owner', t);
    execute format('create policy %I on public.%I for delete to authenticated using (public.aurax_base_owns_data(data, id::text))', 'aurax_'||t||'_delete_owner', t);
  end loop;

  foreach t in array array['restrictions','restriction_codes','banned_users','banned_ips','banned_devices','banned_emails'] loop
    execute format('drop policy if exists %I on public.%I', 'aurax_'||t||'_admin_select', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.aurax_base_is_admin(auth.uid()) or public.aurax_base_owns_data(data, id::text))', 'aurax_'||t||'_admin_select', t);
    execute format('drop policy if exists %I on public.%I', 'aurax_'||t||'_admin_write', t);
    execute format('create policy %I on public.%I for all to authenticated using (public.aurax_base_is_admin(auth.uid())) with check (public.aurax_base_is_admin(auth.uid()))', 'aurax_'||t||'_admin_write', t);
  end loop;
end $$;

-- A sanitized view is used for public profile lists. Never expose provider IDs, e-mail, IP/device hashes or consent internals.
-- Eski kurulumlarda public_profiles bir TABLO olarak kalmış olabilir; görünüme çevirmeden önce
-- silmeden yedek adıyla kenara alınır (veri kaybı olmaz).
do $$
begin
  if exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
             where n.nspname = 'public' and c.relname = 'public_profiles' and c.relkind in ('r','p')) then
    if to_regclass('public.public_profiles_eski_tablo') is not null then
      drop table public.public_profiles_eski_tablo;
    end if;
    alter table public.public_profiles rename to public_profiles_eski_tablo;
  end if;
end $$;

create or replace view public.public_profiles as
select id,
       (data - array[
         'authUid','authEmail','email','googleUid','googleEmail','appleUid','appleEmail',
         'ipHash','deviceHash','restrictionCodeHash','kvkkConsentLogId','birthDate'
       ]::text[]) as data,
       updated_at
from public.users;
grant select on public.public_profiles to authenticated;

create or replace function public.aurax_username_available(p_username text)
returns boolean language plpgsql stable security definer set search_path = public
as $$
declare
  v_username text := lower(btrim(coalesce(p_username,'')));
  v_taken boolean := false;
begin
  if char_length(v_username) < 1 or char_length(v_username) > 40 or v_username = lower('A_UR_A_XX') then
    return false;
  end if;
  if exists (select 1 from public.users u where lower(u.id) = v_username) then
    return false;
  end if;
  return true;
end;
$$;
revoke all on function public.aurax_username_available(text) from public;
grant execute on function public.aurax_username_available(text) to authenticated, service_role;

-- Trusted Edge Functions use this to map a public username to the existing Supabase Auth identity.
-- It exposes only the minimum fields needed for username/password sign-in and is not callable by browsers.
create or replace function public.aurax_lookup_username_login(p_username text)
returns jsonb language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'username', u.id,
    'authUid', u.data ->> 'authUid',
    'authEmail', u.data ->> 'authEmail'
  )
  from public.users u
  where lower(u.id) = lower(btrim(coalesce(p_username,'')))
  limit 1;
$$;
revoke all on function public.aurax_lookup_username_login(text) from public, anon, authenticated;
grant execute on function public.aurax_lookup_username_login(text) to service_role;

create or replace function public.aurax_resolve_oauth_username(p_provider text default 'email')
returns text language plpgsql stable security definer set search_path = public
as $$
declare v_username text;
begin
  if auth.uid() is null then return null; end if;
  select l.data ->> 'username' into v_username
  from public.account_links l where l.id = auth.uid()::text limit 1;
  if v_username is null then
    select u.id into v_username from public.users u where u.data ->> 'authUid' = auth.uid()::text limit 1;
  end if;
  return v_username;
end;
$$;
revoke all on function public.aurax_resolve_oauth_username(text) from public;
grant execute on function public.aurax_resolve_oauth_username(text) to authenticated;

create or replace function public.aurax_get_linked_profile()
returns jsonb language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'username', u.id,
    'displayName', coalesce(u.data ->> 'displayName', concat_ws(' ',u.data ->> 'firstName',u.data ->> 'lastName')),
    'firstName', u.data ->> 'firstName',
    'lastName', u.data ->> 'lastName',
    'authEmail', u.data ->> 'authEmail',
    'role', u.data ->> 'role',
    'avatarUrl', u.data ->> 'avatarUrl'
  )
  from public.users u where auth.uid() is not null and u.data ->> 'authUid' = auth.uid()::text limit 1;
$$;
revoke all on function public.aurax_get_linked_profile() from public;
grant execute on function public.aurax_get_linked_profile() to authenticated;

create or replace function public.aurax_record_login_seen(p_ip_hash text default null, p_device_hash text default null)
returns boolean language plpgsql security definer set search_path = public
as $$
declare v_count integer;
begin
  if auth.uid() is null then return false; end if;
  update public.users u
  set data = u.data || jsonb_build_object(
    'lastSeenAt', (extract(epoch from clock_timestamp()) * 1000)::bigint,
    'ipHash', p_ip_hash,
    'deviceHash', p_device_hash
  )
  where u.data ->> 'authUid' = auth.uid()::text;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke all on function public.aurax_record_login_seen(text,text) from public;
grant execute on function public.aurax_record_login_seen(text,text) to authenticated;

notify pgrst, 'reload schema';

-- ===== Forever restrictions + consent =====
-- ============================================================================
-- Forever: Kısıtlı ban süreleri, kısıtlama kodu saklama ve açık rıza onay kayıtları
-- Supabase Dashboard > SQL Editor bölümünde BİR KEZ çalıştırın.
--
-- Ön koşul: supabase_final_security_setup.sql içindeki public.aurax_base_is_admin(auth.uid())
-- fonksiyonu mevcut olmalıdır (yönetici hesabını tanır).
-- Bu dosya mevcut veriyi silmez; yalnızca yeni tablo/fonksiyon/politika ekler
-- ve restrictions tablosunda yönetici okuma iznini ekler.
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1) KISITLAMA KODLARI
--    Doğrulama kodunun düz metni yalnızca yönetici tarafından okunabilir.
--    Kullanıcılar bu tabloya hiçbir şekilde erişemez (RLS: sadece yönetici).
--    Giriş doğrulaması kodun özeti (hash) üzerinden yapılmaya devam eder.
-- ----------------------------------------------------------------------------
create table if not exists public.restriction_codes (
  id text primary key,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

alter table public.restriction_codes enable row level security;
revoke all on table public.restriction_codes from public, anon;
grant select, insert, update, delete on table public.restriction_codes to authenticated;

drop policy if exists restriction_codes_admin_all on public.restriction_codes;
create policy restriction_codes_admin_all
  on public.restriction_codes for all to authenticated
  using (public.aurax_base_is_admin(auth.uid()))
  with check (public.aurax_base_is_admin(auth.uid()));

create or replace function public.aurax_touch_restriction_codes()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists restriction_codes_touch on public.restriction_codes;
create trigger restriction_codes_touch
  before update on public.restriction_codes
  for each row execute function public.aurax_touch_restriction_codes();

comment on table public.restriction_codes is
  'Yönetici tarafından verilen kısıtlama doğrulama kodlarının düz metni. Yalnızca yönetici okur.';


-- ----------------------------------------------------------------------------
-- 2) KISITLI KULLANICI LİSTESİ
--    Yönetim panelindeki "Kısıtlanan Kullanıcılar" kartı restrictions tablosunu
--    okur. Bu politika yalnızca yöneticiye okuma izni ekler; mevcut izinler
--    değişmez.
-- ----------------------------------------------------------------------------
drop policy if exists restrictions_admin_select on public.restrictions;
create policy restrictions_admin_select
  on public.restrictions for select to authenticated
  using (public.aurax_base_is_admin(auth.uid()));


-- ----------------------------------------------------------------------------
-- 3) AÇIK RIZA METİN SÜRÜMLERİ (değiştirilemez)
--    Onay metninin TAMAMI burada saklanır. Her sürümün SHA-256 özeti
--    (text_hash) otomatik hesaplanır. Metin değişirse yeni bir sürüm
--    numarası ile yeni satır eklenir; eski satırlar güncellenemez/silinemez.
-- ----------------------------------------------------------------------------
create table if not exists public.consent_versions (
  version text primary key,
  consent_text text not null,
  text_hash text not null check (text_hash ~ '^[0-9a-f]{64}$'),
  published_at timestamptz not null default now(),
  unique (version, text_hash)
);

create or replace function public.aurax_consent_versions_fill_hash()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.text_hash := encode(sha256(convert_to(new.consent_text, 'UTF8')), 'hex');
  return new;
end;
$$;

drop trigger if exists consent_versions_fill_hash on public.consent_versions;
create trigger consent_versions_fill_hash
  before insert on public.consent_versions
  for each row execute function public.aurax_consent_versions_fill_hash();

create or replace function public.aurax_consent_versions_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'Onay metni sürümleri değiştirilemez veya silinemez. Yeni metin için yeni sürüm numarası kullanın.' using errcode = '42501';
end;
$$;

drop trigger if exists consent_versions_no_update_delete on public.consent_versions;
create trigger consent_versions_no_update_delete
  before update or delete on public.consent_versions
  for each row execute function public.aurax_consent_versions_immutable();

alter table public.consent_versions enable row level security;
revoke all on table public.consent_versions from public, anon, authenticated;
grant select on table public.consent_versions to authenticated;

drop policy if exists consent_versions_admin_select on public.consent_versions;
create policy consent_versions_admin_select
  on public.consent_versions for select to authenticated
  using (public.aurax_base_is_admin(auth.uid()));

comment on table public.consent_versions is
  'Açık rıza onay metinlerinin tam hali ve SHA-256 özeti. Değiştirilemez.';

-- Mevcut onay metni (uygulamadaki KVKK_CONSENT_TEXT ile birebir aynıdır).
insert into public.consent_versions (version, consent_text)
values ('aurax-acik-riza-v1', $kvkk$AÇIK RIZA METNİ
Forever hesabınızı oluşturmak için aşağıda belirtilen kişisel verilerinizin işlenmesine ilişkin açık rızanız alınmaktadır.

1) İşlenecek veriler: Ad, soyad, kullanıcı adı, doğum tarihi ve bölge bilgisi; kayıt için seçtiğiniz Google veya Apple hesabınızın e-posta adresi ve hesap kimliği. Şifreniz düz metin olarak saklanmaz. Ağ ve cihaz bilgilerinizin güvenlik amaçlı özetleri (hash) kaydedilebilir.
2) Amaçlar: Hesabınızı oluşturmak ve doğrulamak; giriş yapmak; şifre sıfırlama ve şifre değiştirme işlemlerini bu Google/Apple hesabınız üzerinden yürütmek; 15 yaş alt sınırını kontrol etmek; hesap güvenliğini sağlamak; kötüye kullanım ve şikayetleri incelemek; yasal yükümlülüklere uymak.
3) Aktarım: Veriler, kimlik doğrulama ve barındırma hizmeti sağlayıcıları (ör. Google, Apple) aracılığıyla işlenebilir. Yasal bir talep olması hâlinde yetkili kamu kurum ve kuruluşlarıyla paylaşılabilir.
4) Saklama: Verileriniz hesabınız açık olduğu sürece ve ilgili mevzuatın öngördüğü süreler boyunca saklanır. Hesap silme talebiniz, yasal saklama yükümlülükleri saklı kalmak kaydıyla işleme alınır.
5) Haklarınız: KVKK'nın 11. maddesi kapsamında verilerinizin işlenip işlenmediğini öğrenme, düzeltilmesini ve silinmesini isteme, işlenmesine itiraz etme haklarına sahipsiniz.
6) Onay kaydı: Bu onayınız; onaylanan metnin sürüm bilgisi ve özeti, onay tarihi ve saati (saniyeye kadar), hesap kimliğiniz ile güvenlik amaçlı ağ/cihaz özetleri birlikte kayıt altına alınır.
7) Rıza ve hesap zorunluluğu: Açık rızayı vermezseniz ve bir Google veya Apple hesabı bağlamazsanız hesap oluşturulamaz. Onayınızı dilediğiniz zaman geri çekebilirsiniz; geri çekme hesabınızın kapatılmasına yol açabilir.
8) Yaş beyanı: 15 yaşını doldurmuş olduğunuzu beyan edersiniz.$kvkk$)
on conflict (version) do nothing;


-- ----------------------------------------------------------------------------
-- 4) AÇIK RIZA ONAY KAYITLARI (değiştirilemez log)
--    Her kayıt: kullanıcı adı, hesap kimliği, bağlanan Google/Apple hesabı,
--    onaylanan metnin sürümü ve özeti, SUNUCU zamanı (approved_at, tam
--    hassasiyet), İstanbul saatiyle gün/ay/yıl/saat/dakika/saniye kolonları,
--    istemcinin onay kutusunu işaretlediği an (bilgi amaçlı), ağ/cihaz özetleri.
-- ----------------------------------------------------------------------------
create table if not exists public.consent_logs (
  id bigint generated always as identity primary key,
  username text not null,
  auth_uid uuid not null,
  provider text not null check (provider in ('google', 'apple')),
  consent_version text not null,
  consent_text_hash text not null check (consent_text_hash ~ '^[0-9a-f]{64}$'),
  constraint consent_logs_version_fk
    foreign key (consent_version, consent_text_hash)
    references public.consent_versions (version, text_hash),
  checked_at_client timestamptz,
  approved_at timestamptz not null default now(),
  approved_day smallint,
  approved_month smallint,
  approved_year integer,
  approved_hour smallint,
  approved_minute smallint,
  approved_second smallint,
  approved_text_tr text,
  ip_hash text,
  device_hash text
);

create index if not exists consent_logs_username_idx on public.consent_logs (username, approved_at desc);
create index if not exists consent_logs_auth_uid_idx on public.consent_logs (auth_uid);

create or replace function public.aurax_consent_logs_fill_parts()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_tr timestamp := new.approved_at at time zone 'Europe/Istanbul';
begin
  new.approved_day    := extract(day from v_tr)::smallint;
  new.approved_month  := extract(month from v_tr)::smallint;
  new.approved_year   := extract(year from v_tr)::integer;
  new.approved_hour   := extract(hour from v_tr)::smallint;
  new.approved_minute := extract(minute from v_tr)::smallint;
  new.approved_second := floor(extract(second from v_tr))::smallint;
  new.approved_text_tr := to_char(v_tr, 'DD.MM.YYYY HH24:MI:SS');
  return new;
end;
$$;

drop trigger if exists consent_logs_fill_parts on public.consent_logs;
create trigger consent_logs_fill_parts
  before insert on public.consent_logs
  for each row execute function public.aurax_consent_logs_fill_parts();

alter table public.consent_logs enable row level security;
revoke all on table public.consent_logs from public, anon, authenticated;
grant select on table public.consent_logs to authenticated;

drop policy if exists consent_logs_admin_select on public.consent_logs;
create policy consent_logs_admin_select
  on public.consent_logs for select to authenticated
  using (public.aurax_base_is_admin(auth.uid()));

-- Onay kayıtları değiştirilemez ve silinemez (yasal delil bütünlüğü).
create or replace function public.aurax_consent_logs_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'Açık rıza kayıtları değiştirilemez veya silinemez.' using errcode = '42501';
end;
$$;

drop trigger if exists consent_logs_no_update_delete on public.consent_logs;
create trigger consent_logs_no_update_delete
  before update or delete on public.consent_logs
  for each row execute function public.aurax_consent_logs_immutable();

comment on table public.consent_logs is
  'Açık rıza onay kayıtları: kim, hangi metin sürümünü (özetiyle), hangi Google/Apple hesabıyla, sunucu zamanında (gün/ay/yıl/saat/dakika/saniye) onayladı. Değiştirilemez.';


-- ----------------------------------------------------------------------------
-- 5) ONAY KAYDI RPC'Sİ
--    Kayıt sırasında istemci bu fonksiyonu çağırır. Kullanıcı yalnızca kendi
--    hesap kimliğiyle (auth.uid) kayıt oluşturabilir; metin sürümü ve özeti
--    consent_versions'taki kayıtla birebir eşleşmelidir.
-- ----------------------------------------------------------------------------
create or replace function public.aurax_record_consent(
  p_username text,
  p_consent_version text,
  p_consent_text_hash text,
  p_provider text,
  p_checked_at_client timestamptz default null,
  p_ip_hash text default null,
  p_device_hash text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_id bigint;
  v_now timestamptz := now();
  v_tr text;
begin
  if v_uid is null then
    raise exception 'Oturum bulunamadı.' using errcode = '28000';
  end if;
  if p_username is null or char_length(btrim(p_username)) = 0 or char_length(p_username) > 40 then
    raise exception 'Geçersiz kullanıcı adı.' using errcode = '22023';
  end if;
  -- Kullanıcı adı zaten başka bir hesaba bağlıysa kayıt yazılmaz.
  if exists (
    select 1 from public.users u
    where u.id = p_username
      and coalesce(u.data->>'authUid', '') not in ('', v_uid::text)
  ) then
    raise exception 'Bu kullanıcı adı başka bir hesaba ait.' using errcode = '42501';
  end if;
  if p_provider is null or p_provider not in ('google', 'apple') then
    raise exception 'Geçersiz kayıt yöntemi.' using errcode = '22023';
  end if;
  if p_consent_text_hash is null or p_consent_text_hash !~ '^[0-9a-fA-F]{64}$' then
    raise exception 'Geçersiz onay metni özeti.' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.consent_versions cv
    where cv.version = p_consent_version
      and cv.text_hash = lower(p_consent_text_hash)
  ) then
    raise exception 'Onay metni sürümü bulunamadı veya metin uyuşmuyor.' using errcode = '22023';
  end if;

  insert into public.consent_logs (
    username, auth_uid, provider, consent_version, consent_text_hash,
    checked_at_client, approved_at, ip_hash, device_hash
  )
  values (
    p_username, v_uid, p_provider, p_consent_version, lower(p_consent_text_hash),
    p_checked_at_client, v_now, p_ip_hash, p_device_hash
  )
  returning id, approved_text_tr into v_id, v_tr;

  return jsonb_build_object('id', v_id, 'approved_at', v_now, 'approved_text_tr', v_tr);
end;
$$;

revoke all on function public.aurax_record_consent(text, text, text, text, timestamptz, text, text) from public, anon;
grant execute on function public.aurax_record_consent(text, text, text, text, timestamptz, text, text) to authenticated;

comment on function public.aurax_record_consent(text, text, text, text, timestamptz, text, text) is
  'Kayıt sırasında açık rıza onayını sunucu zamanıyla kaydeder. Yalnızca kendi auth.uid değeriyle ve kayıtlı metin sürümüyle yazar.';


-- ----------------------------------------------------------------------------
-- 6) YÖNETİCİ SORGULARI (SQL Editor'de kullanın, örnek)
--
--  Onay kayıtları, tarih ve saat ayrı kolonlarda (İstanbul saati):
--    select username, provider, consent_version,
--           approved_day as gun, approved_month as ay, approved_year as yil,
--           approved_hour as saat, approved_minute as dakika, approved_second as saniye,
--           approved_text_tr, approved_at, checked_at_client
--    from public.consent_logs
--    order by approved_at desc;
--
--  Bir kaydın onayladığı tam metin:
--    select cv.consent_text
--    from public.consent_logs cl
--    join public.consent_versions cv
--      on cv.version = cl.consent_version and cv.text_hash = cl.consent_text_hash
--    where cl.id = 1;
--
--  Bir kullanıcının kısıtlama kodu (yalnızca yönetici):
--    select id, data->>'code' as kod from public.restriction_codes where id = 'kullanici_adi';
-- ----------------------------------------------------------------------------

-- ===== Forever signup =====
-- ============================================================================
-- Forever: KAYIT TAMAMLAMA (atomik)   —   supabase_aura_signup_setup.sql
-- Supabase Dashboard > SQL Editor bölümünde BİR KEZ çalıştırın (tekrar çalıştırmak zararsızdır).
--
-- Ön koşul: supabase_aura_restriction_consent_setup.sql daha önce çalıştırılmış olmalı
-- (consent_versions ve consent_logs tabloları orada oluşur). Mevcut hiçbir veriyi silmez
-- veya değiştirmez; yalnızca tek bir yeni fonksiyon ekler.
--
-- Ne yapar?
--   Kullanıcı "Kayıt Ol"a bastığında istemci bu fonksiyonu TEK çağrıyla çalıştırır ve şunlar
--   AYNI İŞLEMDE (hepsi ya da hiçbiri) Supabase'e yazılır:
--     1) KVKK açık rıza kaydı  -> consent_logs   (SUNUCU saatiyle, İstanbul: GG.AA.YYYY SS:DD:SS;
--                                                  gün/ay/yıl/saat/dakika/saniye ayrı kolonlarda da)
--     2) Kullanıcı profili     -> users          (KVKK onay zamanı profilde de yazılır)
--     3) Hesap bağlantısı      -> account_links
--   Sağlayıcı (Google/Apple) ve e-posta istemciden alınmaz; Supabase Auth kaydından okunur.
--   Yaş (15+), bölge, kullanıcı adı biçimi/benzersizliği ve onay metni özeti sunucuda doğrulanır.
--
-- Hata kodları (istemcide Türkçe gösterilir):
--   AX001 kullanıcı adı alınmış   AX002 hesap zaten bağlı   AX003 doğum tarihi/yaş
--   AX004 bölge geçersiz          AX005 ad/soyad/kullanıcı adı biçimi   AX006 ayrılmış ad
--   AX007 onay metni uyuşmuyor    AX008 oturum/sağlayıcı sorunu
-- ============================================================================

do $$
begin
  if to_regclass('public.users') is null or to_regclass('public.account_links') is null then
    raise exception 'public.users / public.account_links tabloları bulunamadı. Önce temel kurulum SQL dosyalarını çalıştırın.';
  end if;
  if to_regclass('public.consent_logs') is null or to_regclass('public.consent_versions') is null then
    raise exception 'Önce supabase_aura_restriction_consent_setup.sql dosyasını çalıştırın (consent_logs / consent_versions yok).';
  end if;
end
$$;


create or replace function public.aurax_complete_signup(
  p_username          text,
  p_first_name        text,
  p_last_name         text,
  p_birth_date        date,
  p_region            text,
  p_consent_version   text,
  p_consent_text_hash text,
  p_checked_at_client timestamptz default null,
  p_ip_hash           text default null,
  p_device_hash       text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid       uuid := auth.uid();
  v_username  text := btrim(coalesce(p_username, ''));
  v_first     text := btrim(coalesce(p_first_name, ''));
  v_last      text := btrim(coalesce(p_last_name, ''));
  v_email     text;
  v_provider  text;
  v_now       timestamptz := now();
  v_today     date := (now() at time zone 'Europe/Istanbul')::date;
  v_ms        bigint := (extract(epoch from now()) * 1000)::bigint;
  v_log_id    bigint;
  v_stamp     text;
  v_edu_username_taken boolean := false;
begin
  -- 1) Oturum ve sağlayıcı (Auth kaydından; istemciye güvenilmez)
  if v_uid is null then
    raise exception 'Oturum bulunamadı. Google/Apple hesabınızı yeniden seçip tekrar deneyin.' using errcode = 'AX008';
  end if;

  select au.email, coalesce(au.raw_app_meta_data ->> 'provider', '')
    into v_email, v_provider
  from auth.users au
  where au.id = v_uid;

  if v_provider not in ('google', 'apple') then
    raise exception 'Kayıt yalnızca Google veya Apple hesabıyla yapılabilir.' using errcode = 'AX008';
  end if;
  if v_email is null or btrim(v_email) = '' then
    raise exception 'Seçtiğiniz hesapta e-posta bilgisi bulunamadı. Başka bir hesapla deneyin.' using errcode = 'AX008';
  end if;

  -- 2) Biçim doğrulamaları
  if char_length(v_username) < 1 or char_length(v_username) > 40 or v_username ~ '[<>"''`&]' then
    raise exception 'Kullanıcı adı 1-40 karakter olmalı ve <, >, ", '', `, & karakterlerini içermemelidir.' using errcode = 'AX005';
  end if;
  if lower(v_username) = lower('A_UR_A_XX') then
    raise exception 'Bu kullanıcı adı sistem tarafından ayrılmıştır.' using errcode = 'AX006';
  end if;
  if char_length(v_first) < 1 or char_length(v_first) > 60
     or char_length(v_last) < 1 or char_length(v_last) > 60
     or v_first ~ '[<>"''`&]' or v_last ~ '[<>"''`&]' then
    raise exception 'Ad ve soyad 1-60 karakter olmalı ve <, >, ", '', `, & karakterlerini içermemelidir.' using errcode = 'AX005';
  end if;

  if p_birth_date is null or p_birth_date > v_today or p_birth_date < date '1900-01-01' then
    raise exception 'Geçerli bir doğum tarihi girin.' using errcode = 'AX003';
  end if;
  if date_part('year', age(v_today, p_birth_date)) < 15 then
    raise exception 'Forever''e kayıt olabilmek için 15 yaşını doldurmuş olmanız gerekmektedir.' using errcode = 'AX003';
  end if;

  if p_region is null or p_region not in
     ('Türkiye', 'Avrupa', 'Asya', 'Kuzey Amerika', 'Güney Amerika', 'Afrika', 'Okyanusya', 'Orta Doğu') then
    raise exception 'Geçerli bir bölge seçin.' using errcode = 'AX004';
  end if;

  -- 3) Açık rıza metni: istemcinin onayladığı metin, Supabase'deki sürümle birebir aynı olmalı
  if p_consent_text_hash is null
     or p_consent_text_hash !~ '^[0-9a-fA-F]{64}$'
     or not exists (
       select 1 from public.consent_versions cv
       where cv.version = p_consent_version
         and cv.text_hash = lower(p_consent_text_hash)
     ) then
    raise exception 'Onay metni Supabase''teki sürümle uyuşmuyor. supabase_aura_restriction_consent_setup.sql dosyasını çalıştırdığınızdan emin olun.' using errcode = 'AX007';
  end if;

  -- 4) Benzersizlik (büyük/küçük harf fark etmeksizin) ve hesap bağlantısı
  if exists (select 1 from public.users u where lower(u.id::text) = lower(v_username)) then
    raise exception 'Bu kullanıcı adı önceden alınmış.' using errcode = 'AX001';
  end if;
  if exists (select 1 from public.account_links l where l.id::text = v_uid::text)
     or exists (select 1 from public.users u where coalesce(u.data ->> 'authUid', '') = v_uid::text) then
    raise exception 'Bu Google/Apple hesabı zaten bir Forever hesabına bağlı. Giriş yapın.' using errcode = 'AX002';
  end if;

  -- 5) Açık rıza kaydı (sunucu saati; gün/ay/yıl/saat/dakika/saniye kolonlarını tetikleyici doldurur)
  insert into public.consent_logs (
    username, auth_uid, provider, consent_version, consent_text_hash,
    checked_at_client, approved_at, ip_hash, device_hash
  )
  values (
    v_username, v_uid, v_provider, p_consent_version, lower(p_consent_text_hash),
    p_checked_at_client, v_now, p_ip_hash, p_device_hash
  )
  returning id, approved_text_tr into v_log_id, v_stamp;

  -- 6) Kullanıcı profili (istemcinin eskiden yazdığı alanlarla aynı yapı + KVKK onay zamanı)
  begin
    insert into public.users (id, data)
    values (
      v_username,
      jsonb_build_object(
        'username',    v_username,
        'firstName',   v_first,
        'lastName',    v_last,
        'displayName', v_first || ' ' || v_last,
        'region',      p_region,
        'birthDate',   to_char(p_birth_date, 'YYYY-MM-DD'),
        'authUid',     v_uid::text,
        'authEmail',   v_email,
        'googleUid',   case when v_provider = 'google' then v_uid::text end,
        'googleEmail', case when v_provider = 'google' then v_email end,
        'appleUid',    case when v_provider = 'apple'  then v_uid::text end,
        'appleEmail',  case when v_provider = 'apple'  then v_email end,
        'authProvider', v_provider,
        'ipHash',      p_ip_hash,
        'deviceHash',  p_device_hash,
        'createdAt',   v_ms,
        'lastSeenAt',  v_ms,
        'restricted',  false,
        'banned',      false,
        'votes',       0,
        'followers',   '[]'::jsonb,
        'following',   '[]'::jsonb,
        'verified',    false,
        'special',     false,
        'avatarUrl',   null,
        'avatarPath',  null,
        'role',        'user',
        'kvkkApproved',       true,
        'kvkkApprovedAt',     v_stamp,
        'kvkkConsentVersion', p_consent_version,
        'kvkkConsentLogId',   v_log_id
      )
    );
  exception when unique_violation then
    raise exception 'Bu kullanıcı adı önceden alınmış.' using errcode = 'AX001';
  end;

  -- 7) Hesap bağlantısı
  insert into public.account_links (id, data)
  values (
    v_uid::text,
    jsonb_build_object(
      'username',  v_username,
      'authUid',   v_uid::text,
      'googleUid', case when v_provider = 'google' then v_uid::text end,
      'appleUid',  case when v_provider = 'apple'  then v_uid::text end,
      'createdAt', v_ms
    )
  )
  on conflict (id) do update set data = excluded.data;

  return jsonb_build_object(
    'username',         v_username,
    'approved_at',      v_now,
    'approved_text_tr', v_stamp,
    'consent_log_id',   v_log_id
  );
end;
$$;

revoke all on function public.aurax_complete_signup(text, text, text, date, text, text, text, timestamptz, text, text) from public, anon;
grant execute on function public.aurax_complete_signup(text, text, text, date, text, text, text, timestamptz, text, text) to authenticated;

comment on function public.aurax_complete_signup(text, text, text, date, text, text, text, timestamptz, text, text) is
  'Kayıt sonunda KVKK onay logu + kullanıcı profili + hesap bağlantısını tek işlemde yazar. Sağlayıcı/e-posta Auth kaydından okunur.';

-- PostgREST şema önbelleğini yenile (yeni fonksiyon hemen görünsün)
notify pgrst, 'reload schema';


-- ----------------------------------------------------------------------------
-- KONTROL SORGULARI (SQL Editor'de, kayıttan sonra)
--
--  KVKK onayları: gün / ay / yıl / saat / dakika / saniye ayrı ve birleşik (İstanbul saati):
--    select username, provider,
--           approved_day as gg, approved_month as aa, approved_year as yyyy,
--           approved_hour as ss, approved_minute as dd, approved_second as sn,
--           approved_text_tr,            -- örn. 24.10.2026 14:03:09
--           approved_at                  -- sunucu zamanı (UTC, tam hassasiyet)
--    from public.consent_logs order by approved_at desc;
--
--  Profilde de aynı zaman damgası:
--    select id, data->>'kvkkApprovedAt' as kvkk_onay, data->>'kvkkConsentVersion' as surum
--    from public.users order by updated_at desc limit 20;
-- ----------------------------------------------------------------------------

-- ===== Forever status policies =====
-- Forever: Hikâye paylaşma + takipçiye özel görüntüleme izinlerinin birleştirilmiş düzeltmesi.
-- Supabase SQL Editor'de bir kez çalıştırın. Mevcut hikâye verisini silmez.

create or replace function public.aurax_can_view_status(p_owner text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    p_owner = public.aurax_base_current_username(auth.uid())
    or exists (
      select 1
      from public.users viewer
      where viewer.id = public.aurax_base_current_username(auth.uid())
        and coalesce(viewer.data->'following', '[]'::jsonb) ? p_owner
    ),
    false
  );
$$;

revoke all on function public.aurax_can_view_status(text) from public, anon;
grant execute on function public.aurax_can_view_status(text) to authenticated;

alter table public.statuses enable row level security;
grant select, insert, update, delete on public.statuses to authenticated;

drop policy if exists statuses_select_authenticated on public.statuses;
create policy statuses_select_authenticated on public.statuses
for select to authenticated using (public.aurax_can_view_status(id));

drop policy if exists statuses_insert_own on public.statuses;
create policy statuses_insert_own on public.statuses
for insert to authenticated with check (id = public.aurax_base_current_username(auth.uid()));

drop policy if exists statuses_update_own on public.statuses;
create policy statuses_update_own on public.statuses
for update to authenticated using (id = public.aurax_base_current_username(auth.uid()))
with check (id = public.aurax_base_current_username(auth.uid()));

drop policy if exists statuses_delete_own on public.statuses;
create policy statuses_delete_own on public.statuses
for delete to authenticated using (id = public.aurax_base_current_username(auth.uid()));

-- Medya yüklemesini sadece kendi kullanıcı adıyla başlayan dosya yollarına izin vererek sınırla.
drop policy if exists aurax_media_insert on storage.objects;
create policy aurax_media_insert on storage.objects
for insert to authenticated
with check (
  bucket_id = 'media'
  and (
    public.aurax_base_is_admin(auth.uid())
    or name like ('avatars/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('postImages/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('postVideos/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('statusImages/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('statusVideos/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('stickers/' || public.aurax_base_current_username(auth.uid()) || '/%')
    or name like ('room-media/%/' || public.aurax_base_current_username(auth.uid()) || '_%')
  )
);

comment on function public.aurax_can_view_status(text) is
  'Hikâyeler yalnızca sahibi ve hikâye sahibini takip eden Forever kullanıcılarına görünür.';

-- ===== Forever story / emoji =====
-- Forever: Hikâye görünürlüğü/beğenisi ve medya yükleme izinleri
-- Önce `supabase_final_security_setup.sql` dosyasını çalıştırdıktan sonra bu yamayı çalıştırın.
-- Çalışma biçimi: sadece hikâye SELECT politikasını daraltır ve yeni medya yollarına INSERT izni ekler.

create or replace function public.aurax_can_view_status(p_owner text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    p_owner = public.aurax_base_current_username(auth.uid())
    or exists (
      select 1
      from public.users viewer
      where viewer.id = public.aurax_base_current_username(auth.uid())
        and coalesce(viewer.data->'following', '[]'::jsonb) ? p_owner
    ),
    false
  );
$$;

revoke all on function public.aurax_can_view_status(text) from public, anon;
grant execute on function public.aurax_can_view_status(text) to authenticated;

drop policy if exists statuses_select_authenticated on public.statuses;
create policy statuses_select_authenticated
  on public.statuses for select to authenticated
  using (public.aurax_can_view_status(id));

create or replace function public.aurax_toggle_status_like(p_status_owner text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text;
  v_data jsonb;
  v_likes jsonb;
  v_liked boolean;
  v_exp bigint;
begin
  v_actor := public.aurax_base_current_username(auth.uid());
  if v_actor is null or v_actor = '' then
    raise exception 'Forever oturumu bulunamadı.' using errcode = '28000';
  end if;
  if p_status_owner is null or p_status_owner = '' or p_status_owner = v_actor then
    raise exception 'Bu hikâye beğenilemez.' using errcode = '22023';
  end if;
  if not public.aurax_can_view_status(p_status_owner) then
    raise exception 'Bu hikâyeyi görmek için kullanıcıyı takip etmelisiniz.' using errcode = '42501';
  end if;

  select s.data into v_data
  from public.statuses s
  where s.id = p_status_owner
  for update;
  if not found then
    raise exception 'Hikâye bulunamadı.' using errcode = 'P0002';
  end if;

  v_exp := case
    when coalesce(v_data->>'expiresAt', '') ~ '^[0-9]+$' then (v_data->>'expiresAt')::bigint
    when coalesce(v_data->>'createdAt', '') ~ '^[0-9]+$' then (v_data->>'createdAt')::bigint + 86400000
    else 0
  end;
  if v_exp <= (extract(epoch from pg_catalog.clock_timestamp()) * 1000)::bigint then
    raise exception 'Bu hikâyenin süresi dolmuş.' using errcode = '22023';
  end if;

  v_likes := case when pg_catalog.jsonb_typeof(v_data->'likes') = 'array' then v_data->'likes' else '[]'::jsonb end;
  select exists (
    select 1 from pg_catalog.jsonb_array_elements_text(v_likes) as item(value)
    where item.value = v_actor
  ) into v_liked;

  if v_liked then
    select coalesce(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(item.value)), '[]'::jsonb)
      into v_likes
    from pg_catalog.jsonb_array_elements_text(v_likes) as item(value)
    where item.value <> v_actor;
  else
    v_likes := v_likes || pg_catalog.jsonb_build_array(v_actor);
  end if;

  update public.statuses
  set data = pg_catalog.jsonb_set(coalesce(data, '{}'::jsonb), '{likes}', v_likes, true),
      updated_at = pg_catalog.now()
  where id = p_status_owner;

  return pg_catalog.jsonb_build_object('liked', not v_liked, 'likes', v_likes);
end;
$$;

revoke all on function public.aurax_toggle_status_like(text) from public, anon;
grant execute on function public.aurax_toggle_status_like(text) to authenticated;

-- Medya yolunu kullanıcıya bağla. Herkes hikâye/oda medyası adına istediği yolu yükleyemesin.
drop policy if exists aurax_media_insert on storage.objects;
create policy aurax_media_insert on storage.objects
for insert to authenticated
with check (
  bucket_id = 'media'
  and (
    public.aurax_base_is_admin(auth.uid())
    or name like ('avatars/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('postImages/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('postVideos/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('statusImages/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('statusVideos/' || public.aurax_base_current_username(auth.uid()) || '_%')
    or name like ('stickers/' || public.aurax_base_current_username(auth.uid()) || '/%')
    or name like ('room-media/%/' || public.aurax_base_current_username(auth.uid()) || '_%')
  )
);

comment on function public.aurax_can_view_status(text) is
  'Forever hikâyeleri yalnızca sahibi ve hikâye sahibini takip eden kullanıcılar için okunabilir.';
comment on function public.aurax_toggle_status_like(text) is
  'Forever hikâye beğenisini sunucuda atomik olarak aç/kapatır.';

-- ===== Forever push notifications =====
-- Forever: tarayıcı Web Push abonelikleri
-- Bu dosyayı Supabase SQL Editor'de bir kez çalıştırın. Uygulama push aboneliğini push_tokens.data içinde saklar.

create table if not exists public.push_tokens (
  id text primary key,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.push_tokens enable row level security;
grant select, insert, update, delete on public.push_tokens to authenticated;

drop policy if exists aurax_push_tokens_select_own on public.push_tokens;
create policy aurax_push_tokens_select_own on public.push_tokens
for select to authenticated
using (data->>'username' = public.aurax_base_current_username(auth.uid()) or public.aurax_base_is_admin(auth.uid()));

drop policy if exists aurax_push_tokens_insert_own on public.push_tokens;
create policy aurax_push_tokens_insert_own on public.push_tokens
for insert to authenticated
with check (data->>'username' = public.aurax_base_current_username(auth.uid()) or public.aurax_base_is_admin(auth.uid()));

drop policy if exists aurax_push_tokens_update_own on public.push_tokens;
create policy aurax_push_tokens_update_own on public.push_tokens
for update to authenticated
using (data->>'username' = public.aurax_base_current_username(auth.uid()) or public.aurax_base_is_admin(auth.uid()))
with check (data->>'username' = public.aurax_base_current_username(auth.uid()) or public.aurax_base_is_admin(auth.uid()));

drop policy if exists aurax_push_tokens_delete_own on public.push_tokens;
create policy aurax_push_tokens_delete_own on public.push_tokens
for delete to authenticated
using (data->>'username' = public.aurax_base_current_username(auth.uid()) or public.aurax_base_is_admin(auth.uid()));

comment on table public.push_tokens is 'Forever web push subscriptions keyed by subscription hash; private key is stored only in Edge Function secrets.';

-- ===== BAI usage (legacy database identifiers retained) =====
-- BAI günlük kullanım sayacı
-- Supabase Dashboard > SQL Editor bölümünde yalnızca bir kez çalıştırın.
-- Sayaçlar UTC takvim gününe göre tutulur. Mesaj içerikleri bu tabloya kaydedilmez.

create table if not exists public.aurai_usage_daily (
  user_id uuid not null,
  usage_date date not null,
  feature text not null check (feature in ('chat', 'search', 'global')),
  request_count integer not null default 0 check (request_count >= 0),
  updated_at timestamptz not null default now(),
  primary key (user_id, usage_date, feature)
);

alter table public.aurai_usage_daily enable row level security;
revoke all on table public.aurai_usage_daily from public, anon, authenticated;
grant select, insert, update, delete on table public.aurai_usage_daily to service_role;

-- Önceki sürümde tek parametreli bir fonksiyon oluşturulmuş olabileceği için kaldırılır.
-- Yeni fonksiyon, chat/search sayaçlarını birbirinden ayırır ve ayrıca ortak global sayacı tutar.
drop function if exists public.aurai_bump(uuid);
drop function if exists public.aurai_bump(uuid, text);

create function public.aurai_bump(p_user uuid, p_feature text default 'chat')
returns integer
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_count integer;
  v_today date := (now() at time zone 'utc')::date;
begin
  if p_user is null then
    raise exception 'p_user cannot be null';
  end if;
  if p_feature not in ('chat', 'search', 'global') then
    raise exception 'invalid AURAI usage feature';
  end if;

  insert into public.aurai_usage_daily (user_id, usage_date, feature, request_count, updated_at)
  values (p_user, v_today, p_feature, 1, now())
  on conflict (user_id, usage_date, feature)
  do update set
    request_count = aurai_usage_daily.request_count + 1,
    updated_at = now()
  returning request_count into v_count;

  -- Global sayaç gün içindeki ilk isteği aldıysa eski kayıtları temizle; tablo zamanla sınırsız büyümesin.
  if p_feature = 'global' and v_count = 1 then
    delete from public.aurai_usage_daily where usage_date < v_today - 35;
  end if;

  return v_count;
end;
$$;

revoke all on function public.aurai_bump(uuid, text) from public, anon, authenticated;
grant execute on function public.aurai_bump(uuid, text) to service_role;

comment on table public.aurai_usage_daily is 'BAI günlük istek sayaçları; kullanıcı mesajları içermez.';
comment on function public.aurai_bump(uuid, text) is 'Yalnızca service_role tarafından çağrılan atomik günlük kullanım sayacı.';

notify pgrst, 'reload schema';
-- Forever / BAI fixes: safe room RPCs and restriction lifecycle.
-- Run once in Supabase SQL Editor on existing deployments.
-- This migration is non-destructive and keeps existing JSONB document records.

create or replace function public.aurax_resolve_room_id(p_room text)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_id text;
begin
  if auth.uid() is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  if p_room is null or length(trim(p_room)) = 0 or length(p_room) > 120 then
    return null;
  end if;

  select r.id into v_id
  from public.rooms r
  where coalesce(r.data ->> 'deleted', 'false') <> 'true'
    and (r.id = trim(p_room) or lower(coalesce(r.data ->> 'displayName', '')) = lower(trim(p_room)))
  order by case when r.id = trim(p_room) then 0 else 1 end, r.created_at desc
  limit 1;
  return v_id;
end;
$$;

create or replace function public.aurax_join_room(p_room text, p_password text)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_room_id text;
  v_room jsonb;
  v_username text;
  v_is_admin boolean;
  v_restriction jsonb;
  v_has_restriction boolean := false;
  v_until_text text;
  v_now_ms numeric := extract(epoch from clock_timestamp()) * 1000;
begin
  if auth.uid() is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  v_username := public.aurax_base_current_username(auth.uid());
  if v_username is null then
    raise exception 'Forever username not found' using errcode = '42501';
  end if;
  if p_room is null or p_password is null or length(p_room) > 120 or length(p_password) > 256 then
    return false;
  end if;

  select r.id, r.data into v_room_id, v_room
  from public.rooms r
  where r.id = trim(p_room)
     or lower(coalesce(r.data ->> 'displayName', '')) = lower(trim(p_room))
  order by case when r.id = trim(p_room) then 0 else 1 end, r.created_at desc
  limit 1;
  if v_room_id is null or v_room is null then return false; end if;
  if coalesce(v_room ->> 'deleted', 'false') = 'true' then return false; end if;
  -- These flags close access at the system level, even for a room admin.
  if v_room -> 'systemLock' ->> 'locked' = 'true'
     or v_room ->> 'systemLocked' = 'true'
     or v_room ->> 'auracellLocked' = 'true'
     or v_room ->> 'auraCellLocked' = 'true'
     or v_room -> 'auracell' ->> 'locked' = 'true'
     or v_room -> 'auraCell' ->> 'locked' = 'true'
     or v_room -> 'roomAccess' ->> 'systemLocked' = 'true'
     or (v_room -> 'roomAccess' ->> 'locked' = 'true' and coalesce(v_room -> 'roomAccess' ->> 'lockedBy', '') <> '') then
    return false;
  end if;
  if (v_room ->> 'password') is distinct from p_password then return false; end if;

  v_is_admin := public.aurax_base_is_admin(auth.uid());
  if not v_is_admin then
    if v_room -> 'roomAccess' ->> 'locked' = 'true' or v_room ->> 'locked' = 'true' then return false; end if;
    if jsonb_typeof(v_room -> 'restrictedMembers') = 'array' and (v_room -> 'restrictedMembers') ? v_username then return false; end if;

    select r.data into v_restriction from public.restrictions r where r.id = v_username;
    v_has_restriction := found;
    if not v_has_restriction then
      select u.data into v_restriction from public.users u where u.id = v_username;
      v_has_restriction := found;
    end if;
    if v_has_restriction and coalesce(v_restriction ->> 'restricted', 'false') = 'true' then
      v_until_text := nullif(v_restriction ->> 'restrictedUntil', '');
      if v_until_text is null then return false; end if;
      if v_until_text !~ '^[0-9]+([.][0-9]+)?$' then return false; end if;
      if v_until_text::numeric > v_now_ms then return false; end if;
    end if;
  end if;

  if jsonb_typeof(v_room -> 'members') = 'array' and (v_room -> 'members') ? v_username then
    return true;
  end if;
  update public.rooms r
  set data = jsonb_set(
    coalesce(r.data, '{}'::jsonb),
    '{members}',
    case when jsonb_typeof(r.data -> 'members') = 'array'
         then coalesce(r.data -> 'members', '[]'::jsonb) || jsonb_build_array(v_username)
         else jsonb_build_array(v_username)
    end,
    true
  )
  where r.id = v_room_id;
  return found;
end;
$$;

create or replace function public.aurax_admin_list_rooms()
returns table(
  room_id text,
  display_name text,
  owner_username text,
  member_count integer,
  admins jsonb,
  system_locked boolean,
  room_locked boolean
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null or not public.aurax_base_is_admin(auth.uid()) then
    raise exception 'admin only' using errcode = '42501';
  end if;
  return query
  select
    r.id::text,
    coalesce(nullif(r.data ->> 'displayName', ''), r.id)::text,
    coalesce(nullif(r.data ->> 'admin', ''), nullif(r.data ->> 'ownerUsername', ''), nullif(r.data ->> 'creator', ''), '—')::text,
    case when jsonb_typeof(r.data -> 'members') = 'array' then jsonb_array_length(r.data -> 'members') else 0 end,
    case when jsonb_typeof(r.data -> 'admins') = 'array' then r.data -> 'admins' else '[]'::jsonb end,
    (r.data ->> 'systemLocked' = 'true'
      or r.data ->> 'auracellLocked' = 'true'
      or r.data ->> 'auraCellLocked' = 'true'
      or r.data -> 'systemLock' ->> 'locked' = 'true'
      or r.data -> 'auracell' ->> 'locked' = 'true'
      or r.data -> 'auraCell' ->> 'locked' = 'true'
      or r.data -> 'roomAccess' ->> 'systemLocked' = 'true'
      or (r.data -> 'roomAccess' ->> 'locked' = 'true' and coalesce(r.data -> 'roomAccess' ->> 'lockedBy', '') <> '')),
    (r.data -> 'roomAccess' ->> 'locked' = 'true' or r.data ->> 'locked' = 'true')
  from public.rooms r
  where coalesce(r.data ->> 'deleted', 'false') <> 'true'
  order by r.created_at desc;
end;
$$;

create or replace function public.aurax_system_lock_room(p_room text, p_locked boolean, p_reason text default null)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_id text;
  v_actor text;
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
begin
  if auth.uid() is null or not public.aurax_base_is_admin(auth.uid()) then
    raise exception 'admin only' using errcode = '42501';
  end if;
  if p_room is null or length(trim(p_room)) = 0 then return false; end if;
  v_actor := public.aurax_base_current_username(auth.uid());
  select r.id into v_id from public.rooms r
    where r.id = trim(p_room) or lower(coalesce(r.data ->> 'displayName', '')) = lower(trim(p_room))
    order by case when r.id = trim(p_room) then 0 else 1 end, r.created_at desc limit 1;
  if v_id is null then return false; end if;
  update public.rooms r
  set data = jsonb_set(
    jsonb_set(coalesce(r.data, '{}'::jsonb), '{systemLocked}', to_jsonb(coalesce(p_locked, false)), true),
    '{systemLock}',
    jsonb_build_object(
      'locked', coalesce(p_locked, false),
      'reason', case when p_locked then coalesce(nullif(left(p_reason, 500), ''), 'Yönetici tarafından sistem kilidi') else null end,
      'lockedBy', v_actor,
      'lockedAt', v_now_ms
    ),
    true
  )
  where r.id = v_id;
  return found;
end;
$$;

create or replace function public.aurax_clear_verified_restriction(p_username text, p_code text)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor text;
  v_data jsonb;
  v_found boolean := false;
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
begin
  if auth.uid() is null then raise exception 'authentication required' using errcode = '42501'; end if;
  v_actor := public.aurax_base_current_username(auth.uid());
  if not public.aurax_base_is_admin(auth.uid()) and (v_actor is null or v_actor <> p_username) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if p_username is null or p_code !~ '^[0-9]{6}$' then return false; end if;

  select r.data into v_data from public.restrictions r where r.id = p_username;
  v_found := found;
  if not v_found then
    select u.data into v_data from public.users u where u.id = p_username;
    v_found := found;
  end if;
  if not v_found or coalesce(v_data ->> 'restricted', 'false') <> 'true' then return false; end if;
  -- Timed restrictions are never cleared by a code.
  if nullif(v_data ->> 'restrictedUntil', '') is not null then return false; end if;
  if coalesce(v_data ->> 'restrictionCodeHash', '') <> encode(sha256(convert_to(p_code, 'UTF8')), 'hex') then return false; end if;

  update public.restrictions
  set data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
    'restricted', false, 'restrictionCodeHash', null, 'restrictedUntil', null, 'restrictionMode', null,
    'restrictionLiftedAt', v_now_ms, 'restrictionLiftedBy', coalesce(v_actor, 'system')
  )
  where id = p_username;
  update public.users
  set data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
    'restricted', false, 'restrictionCodeHash', null, 'restrictedUntil', null, 'restrictionMode', null,
    'restrictionLiftedAt', v_now_ms, 'restrictionLiftedBy', coalesce(v_actor, 'system')
  )
  where id = p_username;
  delete from public.restriction_codes where id = p_username;
  return true;
end;
$$;

create or replace function public.aurax_clear_expired_restriction(p_username text)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor text;
  v_data jsonb;
  v_found boolean := false;
  v_rest_found boolean := false;
  v_until_text text;
  v_until numeric;
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
begin
  if auth.uid() is null then raise exception 'authentication required' using errcode = '42501'; end if;
  v_actor := public.aurax_base_current_username(auth.uid());
  if not public.aurax_base_is_admin(auth.uid()) and (v_actor is null or v_actor <> p_username) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if p_username is null then return false; end if;

  select r.data into v_data from public.restrictions r where r.id = p_username;
  v_rest_found := found;
  if v_rest_found then
    if coalesce(v_data ->> 'restricted', 'false') = 'true' then
      v_until_text := nullif(v_data ->> 'restrictedUntil', '');
      if v_until_text is null or v_until_text !~ '^[0-9]+([.][0-9]+)?$' then return false; end if;
      v_until := v_until_text::numeric;
      if v_until > v_now_ms then return false; end if;
    end if;
  else
    select u.data into v_data from public.users u where u.id = p_username;
    v_found := found;
    if not v_found or coalesce(v_data ->> 'restricted', 'false') <> 'true' then return false; end if;
    v_until_text := nullif(v_data ->> 'restrictedUntil', '');
    if v_until_text is null or v_until_text !~ '^[0-9]+([.][0-9]+)?$' then return false; end if;
    v_until := v_until_text::numeric;
    if v_until > v_now_ms then return false; end if;
  end if;

  update public.restrictions
  set data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
    'restricted', false, 'restrictionCodeHash', null, 'restrictedUntil', null, 'restrictionMode', null,
    'restrictionExpiredAt', v_now_ms
  )
  where id = p_username;
  update public.users
  set data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
    'restricted', false, 'restrictionCodeHash', null, 'restrictedUntil', null, 'restrictionMode', null,
    'restrictionExpiredAt', v_now_ms
  )
  where id = p_username;
  delete from public.restriction_codes where id = p_username;
  return true;
end;
$$;

revoke all on function public.aurax_resolve_room_id(text) from public, anon;
revoke all on function public.aurax_join_room(text, text) from public, anon;
revoke all on function public.aurax_admin_list_rooms() from public, anon;
revoke all on function public.aurax_system_lock_room(text, boolean, text) from public, anon;
revoke all on function public.aurax_clear_verified_restriction(text, text) from public, anon;
revoke all on function public.aurax_clear_expired_restriction(text) from public, anon;
grant execute on function public.aurax_resolve_room_id(text) to authenticated, service_role;
grant execute on function public.aurax_join_room(text, text) to authenticated, service_role;
grant execute on function public.aurax_admin_list_rooms() to authenticated, service_role;
grant execute on function public.aurax_system_lock_room(text, boolean, text) to authenticated, service_role;
grant execute on function public.aurax_clear_verified_restriction(text, text) to authenticated, service_role;
grant execute on function public.aurax_clear_expired_restriction(text) to authenticated, service_role;

notify pgrst, 'reload schema';
-- ============================================================================
-- FOREVER PLUS — güvenli üyelik, Plus yetkileri ve gönderi sabitleme
-- Yeni kurulum: SUPABASE_TUM_KURULUM.sql dosyasının sonuna eklidir.
-- Mevcut kurulum: bu dosyayı bir kez Supabase SQL Editor üzerinden çalıştırın.
-- ============================================================================

create or replace function public.aurax_base_is_plus_user(p_uid uuid default auth.uid())
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_plus boolean := false;
begin
  if p_uid is null then
    return false;
  end if;
  -- Kullanıcılar yalnızca kendi Plus durumlarını sorgulayabilir; admin ve service_role istisnadır.
  if auth.uid() is not null
     and p_uid is distinct from auth.uid()
     and not public.aurax_base_is_admin(auth.uid()) then
    return false;
  end if;
  select coalesce(u.data ->> 'plusMember', 'false') = 'true'
    into v_plus
  from public.users u
  where u.data ->> 'authUid' = p_uid::text
  limit 1;
  return coalesce(v_plus, false);
end;
$$;
revoke all on function public.aurax_base_is_plus_user(uuid) from public, anon;
grant execute on function public.aurax_base_is_plus_user(uuid) to authenticated, service_role;

-- İstemcinin kendi JSONB profilini düzenleyerek yönetici/Plus/rozet yetkisi kazanmasını önler.
-- Güvenilir SQL Editor / service_role çağrıları (auth.uid() IS NULL) engellenmez.
create or replace function public.aurax_protect_user_entitlements()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key text;
  v_sticker_limit integer;
begin
  if auth.uid() is not null and not public.aurax_base_is_admin(auth.uid()) then
    if tg_op = 'INSERT' then
      foreach v_key in array array[
        'role','sysAdmin','sysAdminCodeHash','plusMember','plusGrantedAt','plusGrantedBy',
        'verified','special','banned','bannedAt','bannedBy'
      ] loop
        new.data := coalesce(new.data, '{}'::jsonb) - v_key;
      end loop;
    else
      foreach v_key in array array[
        'role','sysAdmin','sysAdminCodeHash','plusMember','plusGrantedAt','plusGrantedBy',
        'verified','special','banned','bannedAt','bannedBy'
      ] loop
        if old.data ? v_key then
          new.data := jsonb_set(coalesce(new.data, '{}'::jsonb), array[v_key], old.data -> v_key, true);
        else
          new.data := coalesce(new.data, '{}'::jsonb) - v_key;
        end if;
      end loop;
    end if;
  end if;

  if tg_op = 'INSERT' then
    v_sticker_limit := case
      when coalesce(new.data ->> 'plusMember', 'false') = 'true' then 200
      else 40
    end;
    if jsonb_typeof(new.data -> 'stickers') = 'array'
       and jsonb_array_length(new.data -> 'stickers') > v_sticker_limit then
      new.data := jsonb_set(
        coalesce(new.data, '{}'::jsonb),
        '{stickers}',
        coalesce((
          select jsonb_agg(sticker.value order by sticker.ordinality)
          from jsonb_array_elements(new.data -> 'stickers') with ordinality as sticker(value, ordinality)
          where sticker.ordinality <= v_sticker_limit
        ), '[]'::jsonb),
        true
      );
    end if;
  elsif new.data -> 'stickers' is distinct from old.data -> 'stickers'
     or new.data -> 'plusMember' is distinct from old.data -> 'plusMember' then
    v_sticker_limit := case
      when coalesce(new.data ->> 'plusMember', 'false') = 'true' then 200
      else 40
    end;
    if jsonb_typeof(new.data -> 'stickers') = 'array'
       and jsonb_array_length(new.data -> 'stickers') > v_sticker_limit then
      -- Üyelik iptalinde listenin ilk 40 öğesini koruyarak normal hesaba döndür.
      new.data := jsonb_set(
        coalesce(new.data, '{}'::jsonb),
        '{stickers}',
        coalesce((
          select jsonb_agg(sticker.value order by sticker.ordinality)
          from jsonb_array_elements(new.data -> 'stickers') with ordinality as sticker(value, ordinality)
          where sticker.ordinality <= v_sticker_limit
        ), '[]'::jsonb),
        true
      );
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists aurax_protect_user_entitlements on public.users;
create trigger aurax_protect_user_entitlements
before insert or update on public.users
for each row execute function public.aurax_protect_user_entitlements();

-- Plus üyeliği yalnızca gerçek A_UR_A_XX admin oturumu üzerinden açılır/kapatılır.
create or replace function public.aurax_admin_set_plus_member(p_username text, p_enabled boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_requested text := btrim(coalesce(p_username, ''));
  v_user_id text;
  v_user_data jsonb;
  v_actor text;
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
begin
  if auth.uid() is null
     or not public.aurax_base_is_admin(auth.uid())
     or public.aurax_base_current_username(auth.uid()) is distinct from 'A_UR_A_XX' then
    raise exception 'Only A_UR_A_XX can manage Forever Plus membership.' using errcode = '42501';
  end if;
  if v_requested = '' or length(v_requested) > 40 then
    raise exception 'Geçerli bir kullanıcı adı girin.' using errcode = '22023';
  end if;
  if lower(v_requested) = lower('A_UR_A_XX') then
    raise exception 'Yönetici hesabına Plus üyeliği atanamaz.' using errcode = '22023';
  end if;

  select u.id, u.data
    into v_user_id, v_user_data
  from public.users u
  where lower(u.id) = lower(v_requested)
     or lower(coalesce(u.data ->> 'username', '')) = lower(v_requested)
  order by case when lower(u.id) = lower(v_requested) then 0 else 1 end
  limit 1
  for update;

  if v_user_id is null then
    raise exception 'Bu kullanıcı adıyla eşleşen üye bulunamadı.' using errcode = 'P0002';
  end if;

  v_actor := coalesce(public.aurax_base_current_username(auth.uid()), 'A_UR_A_XX');
  update public.users
  set data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
    'plusMember', coalesce(p_enabled, false),
    'plusGrantedAt', case when coalesce(p_enabled, false) then v_now_ms else null end,
    'plusGrantedBy', case when coalesce(p_enabled, false) then v_actor else null end
  )
  where id = v_user_id;

  return jsonb_build_object(
    'ok', true,
    'userId', v_user_id,
    'username', coalesce(v_user_data ->> 'username', v_user_id),
    'plusMember', coalesce(p_enabled, false)
  );
end;
$$;
revoke all on function public.aurax_admin_set_plus_member(text, boolean) from public, anon;
grant execute on function public.aurax_admin_set_plus_member(text, boolean) to authenticated, service_role;

-- Normal hesaplar pin değerini doğrudan JSONB içine yazarak Plus kuralını aşamaz.
create or replace function public.aurax_guard_post_pin()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text;
  v_is_admin boolean;
begin
  if coalesce(new.data ->> 'pinned', 'false') = 'true' then
    v_is_admin := public.aurax_base_is_admin(auth.uid());
    if not v_is_admin then
      v_actor := public.aurax_base_current_username(auth.uid());
      if not public.aurax_base_is_plus_user(auth.uid())
         or v_actor is null
         or new.data ->> 'author' is distinct from v_actor then
        new.data := jsonb_set(coalesce(new.data, '{}'::jsonb), '{pinned}', 'false'::jsonb, true) - 'pinnedAt' - 'pinnedBy';
      end if;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists aurax_guard_post_pin on public.posts;
create trigger aurax_guard_post_pin
before insert or update on public.posts
for each row execute function public.aurax_guard_post_pin();

-- A_UR_A_XX herhangi bir gönderiyi; Plus üyesi yalnızca kendi gönderisini sabitleyebilir.
create or replace function public.aurax_set_post_pin(p_post text, p_pinned boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text;
  v_is_admin boolean;
  v_post jsonb;
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
begin
  if auth.uid() is null then
    raise exception 'Authentication required.' using errcode = '42501';
  end if;
  v_is_admin := public.aurax_base_is_admin(auth.uid());
  v_actor := public.aurax_base_current_username(auth.uid());

  select p.data into v_post
  from public.posts p
  where p.id = p_post
  for update;
  if v_post is null then
    raise exception 'Gönderi bulunamadı.' using errcode = 'P0002';
  end if;

  if not v_is_admin then
    if not public.aurax_base_is_plus_user(auth.uid()) then
      raise exception 'Forever Plus membership required.' using errcode = '42501';
    end if;
    if v_actor is null or v_post ->> 'author' is distinct from v_actor then
      raise exception 'Plus members can pin only their own posts.' using errcode = '42501';
    end if;
  end if;

  update public.posts
  set data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
    'pinned', coalesce(p_pinned, false),
    'pinnedAt', case when coalesce(p_pinned, false) then v_now_ms else null end,
    'pinnedBy', case when coalesce(p_pinned, false) then v_actor else null end
  )
  where id = p_post;
  return true;
end;
$$;
revoke all on function public.aurax_set_post_pin(text, boolean) from public, anon;
grant execute on function public.aurax_set_post_pin(text, boolean) to authenticated, service_role;




-- Forever medya kovası: public URL kullanımı için public kalır; upsert için sahip SELECT/UPDATE izni tanımlanır.
insert into storage.buckets (id, name, public, file_size_limit)
values ('media', 'media', true, 52428800)
on conflict (id) do update
set public = true,
    file_size_limit = case
      when storage.buckets.file_size_limit is null then null
      else greatest(storage.buckets.file_size_limit, 52428800)
    end;

create or replace function public.aurax_can_manage_media_path(p_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_username text := public.aurax_base_current_username(auth.uid());
begin
  if auth.uid() is null or v_username is null or p_name is null then
    return false;
  end if;
  if public.aurax_base_is_admin(auth.uid()) then
    return true;
  end if;
  return starts_with(p_name, 'avatars/' || v_username || '_')
      or starts_with(p_name, 'postImages/' || v_username || '_')
      or starts_with(p_name, 'postVideos/' || v_username || '_')
      or starts_with(p_name, 'statusImages/' || v_username || '_')
      or starts_with(p_name, 'statusVideos/' || v_username || '_')
      or starts_with(p_name, 'stickers/' || v_username || '/')
      or (starts_with(p_name, 'room-media/') and position('/' || v_username || '_' in p_name) > 0);
end;
$$;
revoke all on function public.aurax_can_manage_media_path(text) from public, anon;
grant execute on function public.aurax_can_manage_media_path(text) to authenticated, service_role;

create or replace function public.aurax_is_animated_sticker_upload(p_name text, p_metadata jsonb)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_animated boolean;
  v_size_text text;
begin
  v_animated := starts_with(coalesce(p_name, ''), 'stickers/')
    and (
      coalesce(p_name, '') ~* '\.(gif|apng|webp)$'
      or lower(coalesce(p_metadata ->> 'mimetype', '')) in ('image/gif','image/apng','image/webp')
    );
  if not v_animated then return false; end if;
  v_size_text := coalesce(p_metadata ->> 'size', '');
  if auth.uid() is not null and public.aurax_base_is_admin(auth.uid()) then return false; end if;
  if not public.aurax_base_is_plus_user(auth.uid()) then return true; end if;
  return case when v_size_text ~ '^[0-9]+$' then v_size_text::bigint > 8388608 else true end;
end;
$$;
revoke all on function public.aurax_is_animated_sticker_upload(text, jsonb) from public, anon;
grant execute on function public.aurax_is_animated_sticker_upload(text, jsonb) to authenticated, service_role;

-- x-upsert kullandığımız için INSERT'in yanında sahip SELECT ve UPDATE politikaları da zorunludur.
drop policy if exists aurax_media_select_own on storage.objects;
create policy aurax_media_select_own on storage.objects
for select to authenticated
using (bucket_id = 'media' and public.aurax_can_manage_media_path(name));

drop policy if exists aurax_media_update_own on storage.objects;
create policy aurax_media_update_own on storage.objects
for update to authenticated
using (bucket_id = 'media' and public.aurax_can_manage_media_path(name))
with check (
  bucket_id = 'media'
  and public.aurax_can_manage_media_path(name)
  and (
    public.aurax_base_is_admin(auth.uid())
    or not public.aurax_is_animated_sticker_upload(name, metadata)
  )
);

drop policy if exists aurax_media_insert on storage.objects;
create policy aurax_media_insert on storage.objects
for insert to authenticated
with check (
  bucket_id = 'media'
  and public.aurax_can_manage_media_path(name)
  and (
    public.aurax_base_is_admin(auth.uid())
    or not public.aurax_is_animated_sticker_upload(name, metadata)
  )
);

notify pgrst, 'reload schema';


-- ============================================================================


-- ============================================================================


-- ============================================================================


-- ============================================================================
-- FOREVER PLUS FEATURE ENFORCEMENT
-- Apply after SUPABASE_TUM_KURULUM.sql on an existing installation.
-- Included by the consolidated setup for new installations.
-- ============================================================================

-- Enforce Discover text-only posting and stamp every new Plus post with a
-- server-generated 12-hour boost. Client JSON cannot forge or extend the boost.
create or replace function public.aurax_guard_plus_post_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text;
  v_is_admin boolean := false;
  v_is_plus boolean := false;
  v_has_media boolean := false;
  v_text text := '';
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
  v_content_changed boolean := false;
begin
  -- Trusted SQL Editor / service_role maintenance writes are not user posts.
  if auth.uid() is null then
    return new;
  end if;

  v_is_admin := public.aurax_base_is_admin(auth.uid());
  v_actor := public.aurax_base_current_username(auth.uid());
  v_is_plus := public.aurax_base_is_plus_user(auth.uid());

  v_text := btrim(coalesce(new.data ->> 'text', ''));
  v_has_media :=
       nullif(btrim(coalesce(new.data ->> 'image', '')), '') is not null
    or nullif(btrim(coalesce(new.data ->> 'video', '')), '') is not null
    or (
      coalesce(jsonb_typeof(new.data -> 'images'), '') = 'array'
      and exists (
        select 1
        from jsonb_array_elements_text(new.data -> 'images') as image_values(image_value)
        where btrim(image_value) <> ''
      )
    );

  if tg_op = 'INSERT' then
    if not v_is_admin and (v_actor is null or new.data ->> 'author' is distinct from v_actor) then
      raise exception 'Gönderi yalnızca oturum açmış kullanıcının kendi adıyla yayınlanabilir.' using errcode = '42501';
    end if;

    if not v_is_admin and v_text <> '' and not v_has_media and not v_is_plus then
      raise exception 'Keşfet''te yalnızca metin içeren gönderiler Forever Plus üyelerine özeldir. Fotoğraf veya video ekleyin.' using errcode = '42501';
    end if;
    if not v_is_admin and v_text = '' and not v_has_media then
      raise exception 'Gönderi metin, fotoğraf veya video içermelidir.' using errcode = '22023';
    end if;

    -- Ignore any boost fields supplied by the browser and calculate them here.
    new.data := coalesce(new.data, '{}'::jsonb) - 'plusBoostedAt' - 'plusBoostUntil';
    if not v_is_admin and v_is_plus then
      new.data := new.data || jsonb_build_object(
        'plusBoostedAt', v_now_ms,
        'plusBoostUntil', v_now_ms + 43200000
      );
    end if;
    return new;
  end if;

  -- The author cannot be reassigned through a client-side JSON document update.
  if not v_is_admin and new.data ->> 'author' is distinct from old.data ->> 'author' then
    raise exception 'Gönderi sahibi değiştirilemez.' using errcode = '42501';
  end if;

  v_content_changed :=
       new.data -> 'text' is distinct from old.data -> 'text'
    or new.data -> 'image' is distinct from old.data -> 'image'
    or new.data -> 'images' is distinct from old.data -> 'images'
    or new.data -> 'video' is distinct from old.data -> 'video';

  if v_content_changed and not v_is_admin then
    if v_actor is null or new.data ->> 'author' is distinct from v_actor then
      raise exception 'Başka bir kullanıcının gönderi içeriği değiştirilemez.' using errcode = '42501';
    end if;
    if v_text <> '' and not v_has_media and not v_is_plus then
      raise exception 'Yalnızca metin içeren gönderiyi düzenlemek Forever Plus üyelerine özeldir.' using errcode = '42501';
    end if;
    if v_text = '' and not v_has_media then
      raise exception 'Gönderi metin, fotoğraf veya video içermelidir.' using errcode = '22023';
    end if;
  end if;

  -- Preserve the original server stamp. Likes/comments/edits cannot reset the timer.
  new.data := coalesce(new.data, '{}'::jsonb) - 'plusBoostedAt' - 'plusBoostUntil';
  if old.data ? 'plusBoostedAt' then
    new.data := jsonb_set(new.data, '{plusBoostedAt}', old.data -> 'plusBoostedAt', true);
  end if;
  if old.data ? 'plusBoostUntil' then
    new.data := jsonb_set(new.data, '{plusBoostUntil}', old.data -> 'plusBoostUntil', true);
  end if;

  return new;
end;
$$;
revoke all on function public.aurax_guard_plus_post_rules() from public, anon, authenticated;
drop trigger if exists aurax_guard_plus_post_rules on public.posts;
create trigger aurax_guard_plus_post_rules
before insert or update on public.posts
for each row execute function public.aurax_guard_plus_post_rules();

-- Normal accounts cannot add the built-in Forever animated sticker pack to a
-- room by bypassing the UI and editing rooms.data.messages directly.
create or replace function public.aurax_guard_room_plus_stickers()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_is_admin boolean := false;
  v_is_plus boolean := false;
  v_new_messages jsonb := '[]'::jsonb;
  v_old_messages jsonb := '[]'::jsonb;
  v_message jsonb;
  v_message_id text;
  v_image text;
begin
  if auth.uid() is null then
    return new;
  end if;

  v_is_admin := public.aurax_base_is_admin(auth.uid());
  if v_is_admin then
    return new;
  end if;
  v_is_plus := public.aurax_base_is_plus_user(auth.uid());
  if v_is_plus then
    return new;
  end if;

  if jsonb_typeof(new.data -> 'messages') = 'array' then
    v_new_messages := new.data -> 'messages';
  end if;
  if tg_op = 'UPDATE' and jsonb_typeof(old.data -> 'messages') = 'array' then
    v_old_messages := old.data -> 'messages';
  end if;

  for v_message in
    select value
    from jsonb_array_elements(v_new_messages)
    where coalesce(value ->> 'img', '') like '%/stickers/forever-pack/%'
  loop
    v_message_id := coalesce(v_message ->> 'id', '');
    v_image := coalesce(v_message ->> 'img', '');
    if not exists (
      select 1
      from jsonb_array_elements(v_old_messages) as prior(value)
      where coalesce(prior.value ->> 'id', '') = v_message_id
        and coalesce(prior.value ->> 'img', '') = v_image
    ) then
      raise exception 'Forever özgün animasyonlu çıkartma paketi yalnızca Plus üyelerine açıktır.' using errcode = '42501';
    end if;
  end loop;

  return new;
end;
$$;
revoke all on function public.aurax_guard_room_plus_stickers() from public, anon, authenticated;
drop trigger if exists aurax_guard_room_plus_stickers on public.rooms;
create trigger aurax_guard_room_plus_stickers
before insert or update on public.rooms
for each row execute function public.aurax_guard_room_plus_stickers();

notify pgrst, 'reload schema';


-- ============================================================================
-- FOREVER AD CAMPAIGNS
-- Admin-only campaign controls and atomic daily impression limits.
-- Apply on an existing Forever Supabase project after the base setup.
-- ============================================================================

create table if not exists public.ad_impressions (
  id text primary key,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.ad_impressions add column if not exists data jsonb not null default '{}'::jsonb;
alter table public.ad_impressions add column if not exists created_at timestamptz not null default now();
alter table public.ad_impressions add column if not exists updated_at timestamptz not null default now();
alter table public.ad_impressions enable row level security;

-- Impression identities and viewer IDs are private. Writes go only through
-- the security-definer functions below.
revoke all on table public.ad_impressions from public, anon, authenticated;
grant all on table public.ad_impressions to service_role;
drop policy if exists aurax_ad_impressions_select_auth on public.ad_impressions;
drop policy if exists aurax_ad_impressions_insert_owner on public.ad_impressions;
drop policy if exists aurax_ad_impressions_update_owner on public.ad_impressions;
drop policy if exists aurax_ad_impressions_delete_owner on public.ad_impressions;

create index if not exists aurax_ad_impressions_post_day_idx
  on public.ad_impressions ((data ->> 'postId'), (data ->> 'impressionDate'));

create or replace function public.aurax_set_post_ad(
  p_post text,
  p_enabled boolean,
  p_daily_impressions integer,
  p_duration_days integer
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_post jsonb;
  v_username text;
  v_now_ms bigint := floor(extract(epoch from pg_catalog.clock_timestamp()) * 1000)::bigint;
  v_end_ms bigint;
begin
  if auth.uid() is null or not public.aurax_base_is_admin(auth.uid()) then
    raise exception 'Bu işlem yalnızca sistem yöneticisi içindir.' using errcode = '42501';
  end if;

  v_username := public.aurax_base_current_username(auth.uid());
  if v_username is distinct from 'A_UR_A_XX' then
    raise exception 'Reklam kampanyalarını yalnızca A_UR_A_XX yönetebilir.' using errcode = '42501';
  end if;
  if p_post is null or length(p_post) = 0 or length(p_post) > 200 or p_enabled is null then
    raise exception 'Geçersiz reklam isteği.' using errcode = '22023';
  end if;
  if p_enabled and (
    p_daily_impressions is null or p_daily_impressions < 1 or p_daily_impressions > 50
    or p_duration_days is null or p_duration_days < 1 or p_duration_days > 3
  ) then
    raise exception 'Günlük gösterim 1-50, kampanya süresi 1-3 gün olmalıdır.' using errcode = '22023';
  end if;

  select p.data into v_post
  from public.posts p
  where p.id = p_post
  for update;

  if not found then
    raise exception 'Reklam yapılacak gönderi bulunamadı.' using errcode = 'P0002';
  end if;
  if v_post ->> 'author' is distinct from 'A_UR_A_XX' then
    raise exception 'Yalnızca A_UR_A_XX hesabının kendi gönderileri reklam olabilir.' using errcode = '42501';
  end if;

  delete from public.ad_impressions
  where data ->> 'postId' = p_post;

  if p_enabled then
    v_end_ms := v_now_ms + (p_duration_days::bigint * 86400000);
    update public.posts
    set data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
      'isAd', true,
      'adDailyImpressions', p_daily_impressions,
      'adDurationDays', p_duration_days,
      'adStartAt', v_now_ms,
      'adEndAt', v_end_ms
    )
    where id = p_post;
  else
    update public.posts
    set data = (coalesce(data, '{}'::jsonb) - 'adStartAt' - 'adEndAt')
      || jsonb_build_object(
        'isAd', false,
        'adDailyImpressions', 0,
        'adDurationDays', 0
      )
    where id = p_post;
  end if;

  return true;
end;
$$;

create or replace function public.aurax_record_ad_impression(p_post text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_post jsonb;
  v_username text;
  v_uid text;
  v_today date := (pg_catalog.clock_timestamp() at time zone 'UTC')::date;
  v_now_ms bigint := floor(extract(epoch from pg_catalog.clock_timestamp()) * 1000)::bigint;
  v_start_text text;
  v_end_text text;
  v_daily_text text;
  v_daily integer;
  v_count integer;
  v_inserted integer;
  v_impression_id text;
begin
  if auth.uid() is null then
    raise exception 'Oturum açmanız gerekiyor.' using errcode = '42501';
  end if;
  if p_post is null or length(p_post) = 0 or length(p_post) > 200 then
    return false;
  end if;

  v_uid := auth.uid()::text;
  v_username := public.aurax_base_current_username(auth.uid());
  if v_username is null or v_username = 'A_UR_A_XX' then
    return false;
  end if;

  -- Serializes all viewers of this campaign before checking the daily cap.
  select p.data into v_post
  from public.posts p
  where p.id = p_post
  for update;

  if not found
     or v_post ->> 'author' is distinct from 'A_UR_A_XX'
     or coalesce(v_post ->> 'isAd', 'false') <> 'true'
     or coalesce(v_post ->> 'pinned', 'false') = 'true' then
    return false;
  end if;

  v_start_text := coalesce(v_post ->> 'adStartAt', '');
  v_end_text := coalesce(v_post ->> 'adEndAt', '');
  v_daily_text := coalesce(v_post ->> 'adDailyImpressions', '');

  if v_start_text !~ '^[0-9]{10,16}$'
     or v_end_text !~ '^[0-9]{10,16}$'
     or v_daily_text !~ '^[0-9]{1,2}$' then
    return false;
  end if;

  if v_start_text::bigint > v_now_ms or v_end_text::bigint <= v_now_ms then
    return false;
  end if;

  v_daily := v_daily_text::integer;
  if v_daily < 1 or v_daily > 50 then
    return false;
  end if;

  select count(*)::integer into v_count
  from public.ad_impressions i
  where i.data ->> 'postId' = p_post
    and i.data ->> 'impressionDate' = v_today::text;

  if v_count >= v_daily then
    return false;
  end if;

  -- A viewer gets at most one impression per campaign per UTC day.
  v_impression_id := p_post || ':' || v_uid || ':' || v_today::text;
  insert into public.ad_impressions (id, data)
  values (
    v_impression_id,
    jsonb_build_object(
      'postId', p_post,
      'userId', v_uid,
      'username', v_username,
      'impressionDate', v_today::text,
      'recordedAt', v_now_ms
    )
  )
  on conflict (id) do nothing;

  get diagnostics v_inserted = row_count;
  return v_inserted = 1;
end;
$$;

revoke all on function public.aurax_set_post_ad(text, boolean, integer, integer) from public, anon;
revoke all on function public.aurax_record_ad_impression(text) from public, anon;
grant execute on function public.aurax_set_post_ad(text, boolean, integer, integer) to authenticated;
grant execute on function public.aurax_record_ad_impression(text) to authenticated;

comment on function public.aurax_set_post_ad(text, boolean, integer, integer)
  is 'Starts or stops an A_UR_A_XX-only ad campaign and resets its daily impression counter.';
comment on function public.aurax_record_ad_impression(text)
  is 'Atomically reserves one campaign impression, at most once per viewer per UTC day and within the daily cap.';

notify pgrst, 'reload schema';


-- ============================================================================

-- ============================================================================

-- ============================================================================

-- ============================================================================

-- ============================================================================
-- LIBERTAG PLUS SÜRELERİ, ARKADAŞ DAVETİ, ÇIKARTMA KORUMASI VE HESAP SİLME LOGU
-- Mevcut kurulum: Supabase SQL Editor üzerinden bir kez çalıştırın.
-- Yeni kurulum: Aynı içerik SUPABASE_TUM_KURULUM.sql dosyasına da eklenmiştir.
-- ============================================================================

-- Plus sorgusu artık plusUntil alanını da kontrol eder (Unix milisaniye).
-- plusUntil olmayan mevcut plusMember=true kayıtları geriye uyumluluk için süresizdir.
create or replace function public.aurax_base_is_plus_user(p_uid uuid default auth.uid())
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_plus boolean := false;
  v_now_ms bigint := (extract(epoch from statement_timestamp()) * 1000)::bigint;
begin
  if p_uid is null then
    return false;
  end if;

  if auth.uid() is not null
     and p_uid is distinct from auth.uid()
     and not public.aurax_base_is_admin(auth.uid()) then
    return false;
  end if;

  select case
    when coalesce(u.data ->> 'plusMember', 'false') <> 'true' then false
    when coalesce(u.data ->> 'plusUntil', '') = '' then true
    when u.data ->> 'plusUntil' ~ '^[0-9]{1,16}$'
      then (u.data ->> 'plusUntil')::bigint > v_now_ms
    else false
  end
  into v_plus
  from public.users u
  where u.data ->> 'authUid' = p_uid::text
  limit 1;

  return coalesce(v_plus, false);
end;
$$;
revoke all on function public.aurax_base_is_plus_user(uuid) from public, anon;
grant execute on function public.aurax_base_is_plus_user(uuid) to authenticated, service_role;


-- Yetki alanları istemciden değiştirilemez. Resmî Plus çıkartmaları kişisel
-- çıkartma listesine de sunucu tarafında filtrelenir.
create or replace function public.aurax_protect_user_entitlements()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key text;
  v_sticker_limit integer;
  v_plus_active boolean := false;
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
  v_stickers jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null
     and not public.aurax_base_is_admin(auth.uid())
     and coalesce(current_setting('app.allow_plus_entitlement_update', true), '') <> 'on' then
    if tg_op = 'INSERT' then
      foreach v_key in array array[
        'role','sysAdmin','sysAdminCodeHash','plusMember','plusGrantedAt','plusGrantedBy','plusUntil',
        'verified','special','banned','bannedAt','bannedBy'
      ] loop
        new.data := coalesce(new.data, '{}'::jsonb) - v_key;
      end loop;
    else
      foreach v_key in array array[
        'role','sysAdmin','sysAdminCodeHash','plusMember','plusGrantedAt','plusGrantedBy','plusUntil',
        'verified','special','banned','bannedAt','bannedBy'
      ] loop
        if old.data ? v_key then
          new.data := jsonb_set(coalesce(new.data, '{}'::jsonb), array[v_key], old.data -> v_key, true);
        else
          new.data := coalesce(new.data, '{}'::jsonb) - v_key;
        end if;
      end loop;
    end if;
  end if;

  v_plus_active := case
    when coalesce(new.data ->> 'plusMember', 'false') <> 'true' then false
    when coalesce(new.data ->> 'plusUntil', '') = '' then true
    when new.data ->> 'plusUntil' ~ '^[0-9]{1,16}$'
      then (new.data ->> 'plusUntil')::bigint > v_now_ms
    else false
  end;
  v_sticker_limit := case when v_plus_active then 200 else 40 end;

  if jsonb_typeof(new.data -> 'stickers') = 'array' then
    select coalesce(jsonb_agg(sticker.value order by sticker.ordinality), '[]'::jsonb)
      into v_stickers
    from jsonb_array_elements(new.data -> 'stickers')
      with ordinality as sticker(value, ordinality)
    where coalesce(sticker.value ->> 'url', '') not like '%/stickers/forever-pack/%';

    if jsonb_array_length(v_stickers) > v_sticker_limit then
      select coalesce(jsonb_agg(sticker.value order by sticker.ordinality), '[]'::jsonb)
        into v_stickers
      from jsonb_array_elements(v_stickers)
        with ordinality as sticker(value, ordinality)
      where sticker.ordinality <= v_sticker_limit;
    end if;

    if v_stickers is distinct from new.data -> 'stickers' then
      new.data := jsonb_set(coalesce(new.data, '{}'::jsonb), '{stickers}', v_stickers, true);
    end if;
  end if;

  return new;
end;
$$;

revoke all on function public.aurax_protect_user_entitlements() from public, anon, authenticated;

drop trigger if exists aurax_protect_user_entitlements on public.users;
create trigger aurax_protect_user_entitlements
before insert or update on public.users
for each row execute function public.aurax_protect_user_entitlements();


-- Yönetici Plus süresini 1-30 gün veya 1-12 takvim ayı olarak belirleyebilir.
create or replace function public.aurax_admin_set_plus_member(
  p_username text,
  p_enabled boolean,
  p_duration_value integer,
  p_duration_unit text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_requested text := btrim(coalesce(p_username, ''));
  v_user_id text;
  v_user_data jsonb;
  v_actor text;
  v_unit text := lower(btrim(coalesce(p_duration_unit, 'days')));
  v_duration integer := coalesce(p_duration_value, 7);
  v_now timestamptz := clock_timestamp();
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
  v_plus_until_ms bigint;
begin
  if auth.uid() is null
     or not public.aurax_base_is_admin(auth.uid())
     or public.aurax_base_current_username(auth.uid()) is distinct from 'A_UR_A_XX' then
    raise exception 'Only A_UR_A_XX can manage LIBERTAG Plus membership.' using errcode = '42501';
  end if;

  if v_requested = '' or length(v_requested) > 40 then
    raise exception 'Geçerli bir kullanıcı adı girin.' using errcode = '22023';
  end if;
  if lower(v_requested) = lower('A_UR_A_XX') then
    raise exception 'Yönetici hesabına Plus üyeliği atanamaz.' using errcode = '22023';
  end if;

  if coalesce(p_enabled, false) then
    if v_unit = 'days' and v_duration between 1 and 30 then
      v_plus_until_ms := v_now_ms + (v_duration::bigint * 86400000);
    elsif v_unit = 'months' and v_duration between 1 and 12 then
      v_plus_until_ms := (extract(epoch from (v_now + make_interval(months => v_duration))) * 1000)::bigint;
    else
      raise exception 'Plus süresi 1-30 gün veya 1-12 ay olmalıdır.' using errcode = '22023';
    end if;
  else
    v_plus_until_ms := null;
  end if;

  select u.id, u.data
    into v_user_id, v_user_data
  from public.users u
  where lower(u.id) = lower(v_requested)
     or lower(coalesce(u.data ->> 'username', '')) = lower(v_requested)
  order by case when lower(u.id) = lower(v_requested) then 0 else 1 end
  limit 1
  for update;

  if v_user_id is null then
    raise exception 'Bu kullanıcı adıyla eşleşen üye bulunamadı.' using errcode = 'P0002';
  end if;

  v_actor := coalesce(public.aurax_base_current_username(auth.uid()), 'A_UR_A_XX');

  update public.users
  set data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
    'plusMember', coalesce(p_enabled, false),
    'plusGrantedAt', case when coalesce(p_enabled, false) then v_now_ms else null end,
    'plusGrantedBy', case when coalesce(p_enabled, false) then v_actor else null end,
    'plusUntil', v_plus_until_ms
  )
  where id = v_user_id;

  return jsonb_build_object(
    'ok', true,
    'userId', v_user_id,
    'username', coalesce(v_user_data ->> 'username', v_user_id),
    'plusMember', coalesce(p_enabled, false),
    'plusUntil', v_plus_until_ms
  );
end;
$$;
revoke all on function public.aurax_admin_set_plus_member(text, boolean, integer, text) from public, anon;
grant execute on function public.aurax_admin_set_plus_member(text, boolean, integer, text) to authenticated, service_role;

-- Eski istemci sürümleri için 2 parametreli imza da sınırlı 7 günlük varsayılanı kullanır.
create or replace function public.aurax_admin_set_plus_member(p_username text, p_enabled boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $wrapper$
begin
  return public.aurax_admin_set_plus_member(p_username, p_enabled, 7, 'days');
end;
$wrapper$;
revoke all on function public.aurax_admin_set_plus_member(text, boolean) from public, anon;
grant execute on function public.aurax_admin_set_plus_member(text, boolean) to authenticated, service_role;


-- Davet kampanyası: popup her hesapta bir kez, kod başına birden çok davet kabul edilir.
create table if not exists public.plus_referral_campaign_views (
  auth_uid uuid primary key,
  shown_at timestamptz not null default clock_timestamp(),
  joined_at timestamptz
);

create table if not exists public.plus_referral_codes (
  owner_auth_uid uuid primary key,
  code text not null unique check (code ~ '^[0-9]{6}$'),
  created_at timestamptz not null default clock_timestamp(),
  is_active boolean not null default true
);

create table if not exists public.plus_referral_redemptions (
  id uuid primary key default gen_random_uuid(),
  inviter_auth_uid uuid not null,
  invitee_auth_uid uuid not null unique,
  code text not null,
  redeemed_at timestamptz not null default clock_timestamp()
);

create table if not exists public.plus_referral_attempts (
  auth_uid uuid primary key,
  window_started_at timestamptz not null default clock_timestamp(),
  attempt_count integer not null default 0
);

alter table public.plus_referral_campaign_views enable row level security;
alter table public.plus_referral_codes enable row level security;
alter table public.plus_referral_redemptions enable row level security;
alter table public.plus_referral_attempts enable row level security;

revoke all on table public.plus_referral_campaign_views from public, anon, authenticated;
revoke all on table public.plus_referral_codes from public, anon, authenticated;
revoke all on table public.plus_referral_redemptions from public, anon, authenticated;
revoke all on table public.plus_referral_attempts from public, anon, authenticated;
grant all on table public.plus_referral_campaign_views to service_role;
grant all on table public.plus_referral_codes to service_role;
grant all on table public.plus_referral_redemptions to service_role;
grant all on table public.plus_referral_attempts to service_role;


create or replace function public.aurax_claim_plus_referral_campaign_popup()
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_username text;
  v_inserted integer := 0;
begin
  if auth.uid() is null then return false; end if;

  select u.id into v_username
  from public.users u
  where u.data ->> 'authUid' = auth.uid()::text
    and coalesce(u.data ->> 'isDeleted', 'false') <> 'true'
  limit 1;

  if v_username is null or upper(v_username) = 'A_UR_A_XX' then
    return false;
  end if;

  insert into public.plus_referral_campaign_views(auth_uid, shown_at)
  values (auth.uid(), clock_timestamp())
  on conflict (auth_uid) do nothing;

  get diagnostics v_inserted = row_count;
  return v_inserted = 1;
end;
$$;
revoke all on function public.aurax_claim_plus_referral_campaign_popup() from public, anon;
grant execute on function public.aurax_claim_plus_referral_campaign_popup() to authenticated;


create or replace function public.aurax_create_plus_referral_code()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_username text;
  v_code text;
  v_try integer;
begin
  if auth.uid() is null then
    raise exception 'Giriş yapmanız gerekiyor.' using errcode = '42501';
  end if;

  select u.id into v_username
  from public.users u
  where u.data ->> 'authUid' = auth.uid()::text
    and coalesce(u.data ->> 'isDeleted', 'false') <> 'true'
  limit 1;

  if v_username is null or upper(v_username) = 'A_UR_A_XX' then
    raise exception 'Davet kodu bu hesap için kullanılamıyor.' using errcode = '42501';
  end if;

  insert into public.plus_referral_campaign_views(auth_uid, shown_at, joined_at)
  values (auth.uid(), clock_timestamp(), clock_timestamp())
  on conflict (auth_uid) do update
    set joined_at = coalesce(public.plus_referral_campaign_views.joined_at, excluded.joined_at);

  select c.code into v_code
  from public.plus_referral_codes c
  where c.owner_auth_uid = auth.uid() and c.is_active = true
  limit 1;

  if v_code is not null then
    return jsonb_build_object('ok', true, 'code', v_code, 'username', v_username);
  end if;

  for v_try in 1..30 loop
    v_code := lpad(floor(random() * 1000000)::integer::text, 6, '0');
    begin
      insert into public.plus_referral_codes(owner_auth_uid, code)
      values (auth.uid(), v_code);
      return jsonb_build_object('ok', true, 'code', v_code, 'username', v_username);
    exception when unique_violation then
      select c.code into v_code
      from public.plus_referral_codes c
      where c.owner_auth_uid = auth.uid() and c.is_active = true
      limit 1;
      if v_code is not null then
        return jsonb_build_object('ok', true, 'code', v_code, 'username', v_username);
      end if;
    end;
  end loop;

  raise exception 'Davet kodu oluşturulamadı, tekrar deneyin.' using errcode = '55000';
end;
$$;
revoke all on function public.aurax_create_plus_referral_code() from public, anon;
grant execute on function public.aurax_create_plus_referral_code() to authenticated;


create or replace function public.aurax_redeem_plus_referral_code(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code text := btrim(coalesce(p_code, ''));
  v_inviter_uid uuid;
  v_inviter_user_id text;
  v_inviter_data jsonb;
  v_invitee_user_id text;
  v_attempts integer;
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
  v_current_until bigint;
  v_new_until bigint;
  v_plus_active boolean := false;
begin
  if auth.uid() is null then
    raise exception 'Giriş yapmanız gerekiyor.' using errcode = '42501';
  end if;

  if v_code !~ '^[0-9]{6}$' then
    return jsonb_build_object('ok', false, 'reason', 'invalid_code',
      'message', 'Davet kodu 6 rakamdan oluşmalıdır.');
  end if;

  insert into public.plus_referral_attempts(auth_uid, window_started_at, attempt_count)
  values (auth.uid(), clock_timestamp(), 1)
  on conflict (auth_uid) do update
    set window_started_at = case
          when public.plus_referral_attempts.window_started_at < clock_timestamp() - interval '1 day'
            then clock_timestamp()
          else public.plus_referral_attempts.window_started_at
        end,
        attempt_count = case
          when public.plus_referral_attempts.window_started_at < clock_timestamp() - interval '1 day'
            then 1
          else public.plus_referral_attempts.attempt_count + 1
        end;

  select a.attempt_count into v_attempts
  from public.plus_referral_attempts a where a.auth_uid = auth.uid();

  if coalesce(v_attempts, 0) > 10 then
    return jsonb_build_object('ok', false, 'reason', 'rate_limited',
      'message', 'Çok fazla kod denemesi yapıldı. Daha sonra tekrar deneyin.');
  end if;

  select u.id into v_invitee_user_id
  from public.users u
  where u.data ->> 'authUid' = auth.uid()::text
    and coalesce(u.data ->> 'isDeleted', 'false') <> 'true'
  limit 1;

  if v_invitee_user_id is null then
    return jsonb_build_object('ok', false, 'reason', 'account_missing',
      'message', 'Kayıt tamamlanmadan davet kodu kullanılamaz.');
  end if;

  if exists (
    select 1 from public.plus_referral_redemptions r
    where r.invitee_auth_uid = auth.uid()
  ) then
    return jsonb_build_object('ok', false, 'reason', 'already_used',
      'message', 'Bu hesap daha önce bir davet kodu kullanmış.');
  end if;

  select c.owner_auth_uid into v_inviter_uid
  from public.plus_referral_codes c
  where c.code = v_code and c.is_active = true
  limit 1;

  if v_inviter_uid is null then
    return jsonb_build_object('ok', false, 'reason', 'not_found',
      'message', 'Davet kodu bulunamadı veya artık etkin değil.');
  end if;

  if v_inviter_uid = auth.uid() then
    return jsonb_build_object('ok', false, 'reason', 'self_referral',
      'message', 'Kendi davet kodunuzu kullanamazsınız.');
  end if;

  select u.id, u.data into v_inviter_user_id, v_inviter_data
  from public.users u
  where u.data ->> 'authUid' = v_inviter_uid::text
    and coalesce(u.data ->> 'isDeleted', 'false') <> 'true'
  limit 1
  for update;

  if v_inviter_user_id is null then
    update public.plus_referral_codes set is_active = false
    where owner_auth_uid = v_inviter_uid;
    return jsonb_build_object('ok', false, 'reason', 'owner_missing',
      'message', 'Davet kodunun sahibi artık etkin bir hesap kullanmıyor.');
  end if;

  insert into public.plus_referral_redemptions(
    inviter_auth_uid, invitee_auth_uid, code
  ) values (
    v_inviter_uid, auth.uid(), v_code
  )
  on conflict (invitee_auth_uid) do nothing;

  if not found then
    return jsonb_build_object('ok', false, 'reason', 'already_used',
      'message', 'Bu hesap daha önce bir davet kodu kullanmış.');
  end if;

  v_plus_active := case
    when coalesce(v_inviter_data ->> 'plusMember', 'false') <> 'true' then false
    when coalesce(v_inviter_data ->> 'plusUntil', '') = '' then true
    when v_inviter_data ->> 'plusUntil' ~ '^[0-9]{1,16}$'
      then (v_inviter_data ->> 'plusUntil')::bigint > v_now_ms
    else false
  end;

  -- Süresiz Plus sahibi zaten üyedir; süreli/normal üyeye 7 gün eklenir.
  if v_plus_active and coalesce(v_inviter_data ->> 'plusUntil', '') = '' then
    return jsonb_build_object('ok', true, 'bonusApplied', false, 'permanentPlus', true,
      'message', 'Davet kodu kabul edildi. Davet sahibi zaten süresiz Plus üyesi.');
  end if;

  if v_plus_active and v_inviter_data ->> 'plusUntil' ~ '^[0-9]{1,16}$' then
    v_current_until := (v_inviter_data ->> 'plusUntil')::bigint;
  else
    v_current_until := v_now_ms;
  end if;
  v_new_until := greatest(v_now_ms, coalesce(v_current_until, v_now_ms)) + 604800000;

  perform set_config('app.allow_plus_entitlement_update', 'on', true);
  update public.users
  set data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
    'plusMember', true,
    'plusGrantedAt', case
      when v_plus_active then coalesce(nullif(data ->> 'plusGrantedAt', '')::bigint, v_now_ms)
      else v_now_ms
    end,
    'plusGrantedBy', 'davet',
    'plusUntil', v_new_until
  )
  where id = v_inviter_user_id;

  return jsonb_build_object(
    'ok', true,
    'bonusApplied', true,
    'inviterUsername', v_inviter_user_id,
    'plusUntil', v_new_until,
    'message', 'Davet kodu kabul edildi. Davet sahibi 7 günlük Plus kazandı.'
  );
end;
$$;
revoke all on function public.aurax_redeem_plus_referral_code(text) from public, anon;
grant execute on function public.aurax_redeem_plus_referral_code(text) to authenticated;


-- Kimliksiz hesap silme denetimi. Kullanıcı adı, e-posta, Auth UID ve IP tutulmaz.
create table if not exists public.account_deletion_audit (
  event_id uuid primary key default gen_random_uuid(),
  requested_at timestamptz not null default clock_timestamp(),
  completed_at timestamptz,
  status text not null default 'started'
    check (status in ('started', 'completed', 'failed')),
  method text not null default 'self_service',
  removed_counts jsonb not null default '{}'::jsonb,
  retention_until timestamptz not null default (clock_timestamp() + interval '3 years')
);

create index if not exists account_deletion_audit_retention_until_idx
  on public.account_deletion_audit(retention_until);

alter table public.account_deletion_audit enable row level security;
revoke all on table public.account_deletion_audit from public, anon, authenticated;
grant all on table public.account_deletion_audit to service_role;

comment on table public.account_deletion_audit is
  'Kimlik bilgisi içermeyen hesap silme denetim kayıtları. retention_until tarihinden önce silinmemelidir.';


-- Kapalı oda sohbetinde normal üyelerin mesaj dizisini güncellemesini veritabanında da engelle.
-- İstemci kontrolü tek başına yeterli olmadığından bu kontrol mevcut üyelik korumasına eklenir.
create or replace function public.aurax_rooms_member_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user text;
  v_key text;
  v_old_members jsonb;
  v_new_members jsonb;
  v_diff int;
begin
  if auth.uid() is null then return new; end if;

  if public.aurax_room_is_manager(old.data) then return new; end if;
  if public.aurax_base_owns_data(old.data, old.id) then return new; end if;

  v_user := public.aurax_base_current_username(auth.uid());
  if v_user is null then
    raise exception 'Bu odayı değiştirme yetkin yok.' using errcode = '42501';
  end if;

  for v_key in
    select k
    from (
      select jsonb_object_keys(old.data) as k
      union
      select jsonb_object_keys(new.data)
    ) s
  loop
    if (old.data -> v_key) is not distinct from (new.data -> v_key) then
      continue;
    end if;

    if v_key in ('messages', 'drawing', 'youtubeSync', 'youtubeQueue', 'youtubeCurrentIndex') then
      if not public.aurax_room_has_member(old.data) then
        raise exception 'Bu odanın üyesi değilsin.' using errcode = '42501';
      end if;

      if v_key = 'messages'
         and coalesce(old.data ->> 'chatDisabled', 'false') = 'true' then
        raise exception 'Oda sohbeti yönetici tarafından kapatıldı. Yalnızca oda yöneticileri yazabilir.'
          using errcode = '42501';
      end if;
      continue;
    end if;

    if v_key = 'members' then
      v_old_members := case
        when jsonb_typeof(old.data -> 'members') = 'array' then old.data -> 'members'
        else '[]'::jsonb
      end;
      v_new_members := case
        when jsonb_typeof(new.data -> 'members') = 'array' then new.data -> 'members'
        else '[]'::jsonb
      end;

      select count(*) into v_diff
      from (
        (select e from jsonb_array_elements_text(v_old_members) as t(e)
         except
         select e from jsonb_array_elements_text(v_new_members) as t(e))
        union all
        (select e from jsonb_array_elements_text(v_new_members) as t(e)
         except
         select e from jsonb_array_elements_text(v_old_members) as t(e))
      ) d
      where d.e is distinct from v_user;

      if v_diff > 0 then
        raise exception 'Üye listesini yalnızca oda yöneticisi değiştirebilir.' using errcode = '42501';
      end if;
      continue;
    end if;

    raise exception 'Oda ayarını (%) yalnızca oda yöneticisi değiştirebilir.', v_key
      using errcode = '42501';
  end loop;

  return new;
end;
$$;
revoke all on function public.aurax_rooms_member_guard() from public, anon, authenticated;

notify pgrst, 'reload schema';

-- Push bildirimleri için servis-rolüyle sınırlı atomik rate limit.
-- Anahtarlar istemci IP/kullanıcı kimlikleri yerine SHA-256 özeti olarak saklanır.
create table if not exists public.aurax_edge_rate_limits (
  key_hash text primary key check (key_hash ~ '^[0-9a-f]{64}$'),
  window_started_at timestamptz not null,
  attempts integer not null default 0 check (attempts >= 0),
  updated_at timestamptz not null default clock_timestamp()
);

create index if not exists aurax_edge_rate_limits_updated_at_idx
  on public.aurax_edge_rate_limits(updated_at);

alter table public.aurax_edge_rate_limits enable row level security;
revoke all on table public.aurax_edge_rate_limits from public, anon, authenticated;
grant all on table public.aurax_edge_rate_limits to service_role;

create or replace function public.aurax_consume_rate_limit(
  p_key_hash text,
  p_max_attempts integer default 10,
  p_window_seconds integer default 900
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_attempts integer;
  v_window_started timestamptz;
begin
  if coalesce(current_setting('request.jwt.claim.role', true), '') <> 'service_role' then
    raise exception 'Only service_role may consume edge rate limits.' using errcode = '42501';
  end if;

  if p_key_hash is null or p_key_hash !~ '^[0-9a-f]{64}$'
     or p_max_attempts is null or p_max_attempts < 1 or p_max_attempts > 10000
     or p_window_seconds is null or p_window_seconds < 1 or p_window_seconds > 86400 then
    raise exception 'Invalid edge rate limit arguments.' using errcode = '22023';
  end if;

  insert into public.aurax_edge_rate_limits(key_hash, window_started_at, attempts, updated_at)
  values (p_key_hash, v_now, 1, v_now)
  on conflict (key_hash) do update
    set window_started_at = case
          when public.aurax_edge_rate_limits.window_started_at
               <= v_now - make_interval(secs => p_window_seconds)
            then v_now
          else public.aurax_edge_rate_limits.window_started_at
        end,
        attempts = case
          when public.aurax_edge_rate_limits.window_started_at
               <= v_now - make_interval(secs => p_window_seconds)
            then 1
          else public.aurax_edge_rate_limits.attempts + 1
        end,
        updated_at = v_now
  returning attempts, window_started_at
    into v_attempts, v_window_started;

  return jsonb_build_object(
    'allowed', v_attempts <= p_max_attempts,
    'attempts', v_attempts,
    'retryAfterSeconds',
      greatest(0, ceil(extract(epoch from (v_window_started + make_interval(secs => p_window_seconds) - v_now)))::integer)
  );
end;
$$;

revoke all on function public.aurax_consume_rate_limit(text, integer, integer)
  from public, anon, authenticated;
grant execute on function public.aurax_consume_rate_limit(text, integer, integer)
  to service_role;

notify pgrst, 'reload schema';

-- LIBERTAG ROOM REACTIONS + ADMIN PLUS ACCESS MIGRATION
-- LIBERTAG: allow safe emoji-only reactions while a room's chat is disabled.
create or replace function public.aurax_rooms_member_guard()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user text;
  v_key text;
  v_old_members jsonb;
  v_new_members jsonb;
  v_diff int;
  v_old_messages jsonb;
  v_new_messages jsonb;
  v_old_message jsonb;
  v_new_message jsonb;
  v_old_reactions jsonb;
  v_new_reactions jsonb;
  v_old_reaction_list jsonb;
  v_new_reaction_list jsonb;
  v_message_index int;
  v_emoji text;
  v_old_others text[];
  v_new_others text[];
  v_self_count int;
begin
  if auth.uid() is null then return new; end if;

  if public.aurax_room_is_manager(old.data) then return new; end if;
  if public.aurax_base_owns_data(old.data, old.id) then return new; end if;

  v_user := public.aurax_base_current_username(auth.uid());
  if v_user is null then
    raise exception 'Bu odayı değiştirme yetkin yok.' using errcode = '42501';
  end if;

  for v_key in
    select k
    from (
      select jsonb_object_keys(old.data) as k
      union
      select jsonb_object_keys(new.data) as k
    ) s
  loop
    if (old.data -> v_key) is not distinct from (new.data -> v_key) then
      continue;
    end if;

    if v_key in ('messages', 'drawing', 'youtubeSync', 'youtubeQueue', 'youtubeCurrentIndex') then
      if not public.aurax_room_has_member(old.data) then
        raise exception 'Bu odanın üyesi değilsin.' using errcode = '42501';
      end if;

      -- Chat kapalıyken sadece mevcut mesajlardaki kendi emoji tepkileri değişebilir.
      if v_key = 'messages'
         and coalesce(old.data ->> 'chatDisabled', 'false') = 'true' then
        v_old_messages := old.data -> 'messages';
        v_new_messages := new.data -> 'messages';

        if jsonb_typeof(v_old_messages) <> 'array'
           or jsonb_typeof(v_new_messages) <> 'array'
           or jsonb_array_length(v_old_messages) <> jsonb_array_length(v_new_messages) then
          raise exception 'Oda sohbeti kapalı. Yalnızca mevcut mesajlara emoji tepkisi verebilirsin.'
            using errcode = '42501';
        end if;

        for v_message_index in 0..jsonb_array_length(v_old_messages) - 1 loop
          v_old_message := v_old_messages -> v_message_index;
          v_new_message := v_new_messages -> v_message_index;

          if jsonb_typeof(v_old_message) <> 'object'
             or jsonb_typeof(v_new_message) <> 'object'
             or (v_old_message - 'reactions') is distinct from (v_new_message - 'reactions') then
            raise exception 'Oda sohbeti kapalı. Mesaj içeriği değiştirilemez; yalnızca emoji tepkisi verilebilir.'
              using errcode = '42501';
          end if;

          v_old_reactions := case when v_old_message ? 'reactions'
            then v_old_message -> 'reactions' else '{}'::jsonb end;
          v_new_reactions := case when v_new_message ? 'reactions'
            then v_new_message -> 'reactions' else '{}'::jsonb end;

          if jsonb_typeof(v_old_reactions) <> 'object'
             or jsonb_typeof(v_new_reactions) <> 'object' then
            raise exception 'Geçersiz emoji tepki verisi.' using errcode = '42501';
          end if;

          for v_emoji in
            select k from jsonb_object_keys(v_old_reactions) as old_keys(k)
            union
            select k from jsonb_object_keys(v_new_reactions) as new_keys(k)
          loop
            v_old_reaction_list := coalesce(v_old_reactions -> v_emoji, '[]'::jsonb);
            v_new_reaction_list := coalesce(v_new_reactions -> v_emoji, '[]'::jsonb);

            if jsonb_typeof(v_old_reaction_list) <> 'array'
               or jsonb_typeof(v_new_reaction_list) <> 'array' then
              raise exception 'Geçersiz emoji tepki listesi.' using errcode = '42501';
            end if;

            select coalesce(array_agg(e order by e), array[]::text[])
              into v_old_others
              from jsonb_array_elements_text(v_old_reaction_list) as x(e)
             where e <> v_user;

            select coalesce(array_agg(e order by e), array[]::text[])
              into v_new_others
              from jsonb_array_elements_text(v_new_reaction_list) as x(e)
             where e <> v_user;

            if v_old_others is distinct from v_new_others then
              raise exception 'Yalnızca kendi emoji tepkilerini değiştirebilirsin.'
                using errcode = '42501';
            end if;

            select count(*) into v_self_count
              from jsonb_array_elements_text(v_new_reaction_list) as x(e)
             where e = v_user;

            if v_self_count > 1 then
              raise exception 'Aynı emojiye birden fazla tepki ekleyemezsin.'
                using errcode = '42501';
            end if;
          end loop;
        end loop;
      end if;

      continue;
    end if;

    if v_key = 'members' then
      v_old_members := case
        when jsonb_typeof(old.data -> 'members') = 'array' then old.data -> 'members'
        else '[]'::jsonb
      end;
      v_new_members := case
        when jsonb_typeof(new.data -> 'members') = 'array' then new.data -> 'members'
        else '[]'::jsonb
      end;

      select count(*) into v_diff
      from (
        (select e from jsonb_array_elements_text(v_old_members) as t(e)
         except
         select e from jsonb_array_elements_text(v_new_members) as t(e))
        union all
        (select e from jsonb_array_elements_text(v_new_members) as t(e)
         except
         select e from jsonb_array_elements_text(v_old_members) as t(e))
      ) d
      where d.e is distinct from v_user;

      if v_diff > 0 then
        raise exception 'Üye listesini yalnızca oda yöneticisi değiştirebilir.' using errcode = '42501';
      end if;
      continue;
    end if;

    raise exception 'Oda ayarını (%) yalnızca oda yöneticisi değiştirebilir.', v_key
      using errcode = '42501';
  end loop;

  return new;
end;
$function$;

-- LIBERTAG yöneticisine Plus dâhil tüm kullanıcı özelliklerini aç.
create or replace function public.aurax_base_is_plus_user(p_uid uuid default auth.uid())
returns boolean
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_plus boolean := false;
  v_now_ms bigint := (extract(epoch from statement_timestamp()) * 1000)::bigint;
begin
  if p_uid is null then
    return false;
  end if;

  if auth.uid() is not null
     and p_uid is distinct from auth.uid()
     and not public.aurax_base_is_admin(auth.uid()) then
    return false;
  end if;

  if public.aurax_base_is_admin(p_uid) then
    return true;
  end if;

  select case
    when coalesce(u.data ->> 'plusMember', 'false') <> 'true' then false
    when coalesce(u.data ->> 'plusUntil', '') = '' then true
    when u.data ->> 'plusUntil' ~ '^[0-9]{1,16}$'
      then (u.data ->> 'plusUntil')::bigint > v_now_ms
    else false
  end
  into v_plus
  from public.users u
  where u.data ->> 'authUid' = p_uid::text
  limit 1;

  return coalesce(v_plus, false);
end;
$function$;

notify pgrst, 'reload schema';

-- LIBERTAG FEED, COMMENT LIKES AND CLOSED-APP WEB PUSH
-- LIBERTAG community feed, comment likes and closed-app Web Push
-- This migration contains no secret values. Before deployment, provision these
-- four names in Supabase Vault:
--   libertag_web_push_vapid_public
--   libertag_web_push_vapid_private
--   libertag_web_push_vapid_subject
--   libertag_push_webhook_secret
-- The live project has these Vault entries already configured.

create extension if not exists pg_net;

create or replace function public.aurax_get_push_runtime_secrets()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $function$
  select coalesce(jsonb_object_agg(name, decrypted_secret), '{}'::jsonb)
  from vault.decrypted_secrets
  where name in (
    'libertag_web_push_vapid_public',
    'libertag_web_push_vapid_private',
    'libertag_web_push_vapid_subject',
    'libertag_push_webhook_secret'
  );
$function$;

revoke all on function public.aurax_get_push_runtime_secrets() from public, anon, authenticated;
grant execute on function public.aurax_get_push_runtime_secrets() to service_role;

create or replace function public.aurax_dispatch_notification_push()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_secret text;
  v_recipient text;
  v_sender text;
begin
  v_recipient := coalesce(new.data ->> 'to', '');
  v_sender := coalesce(new.data ->> 'from', '');
  if v_recipient = '' or v_recipient = v_sender then
    return new;
  end if;

  select decrypted_secret into v_secret
  from vault.decrypted_secrets
  where name = 'libertag_push_webhook_secret'
  limit 1;

  if coalesce(v_secret, '') = '' then
    raise warning 'LIBERTAG push webhook secret is not configured in Vault.';
    return new;
  end if;

  perform net.http_post(
    url := 'https://zblbsjmtituericpmazj.supabase.co/functions/v1/push-notify',
    body := jsonb_build_object('notificationId', new.id),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-libertag-push-secret', v_secret
    ),
    timeout_milliseconds := 5000
  );
  return new;
end;
$function$;

revoke all on function public.aurax_dispatch_notification_push() from public, anon, authenticated;

drop trigger if exists aurax_notifications_dispatch_push on public.notifications;
create trigger aurax_notifications_dispatch_push
after insert on public.notifications
for each row execute function public.aurax_dispatch_notification_push();

create or replace function public.aurax_toggle_comment_like(
  p_post_id text,
  p_comment_index integer
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_username text;
  v_post jsonb;
  v_comments jsonb;
  v_comment jsonb;
  v_liked_by jsonb;
  v_new_liked_by jsonb;
  v_liked boolean;
begin
  if auth.uid() is null then
    raise exception 'Yorum beğenmek için giriş yapmalısın.' using errcode = '28000';
  end if;

  v_username := public.aurax_base_current_username(auth.uid());
  if coalesce(v_username, '') = '' then
    raise exception 'LIBERTAG hesabı doğrulanamadı.' using errcode = '42501';
  end if;

  if p_post_id is null or btrim(p_post_id) = ''
     or p_comment_index is null or p_comment_index < 0 then
    raise exception 'Gönderi veya yorum bilgisi geçersiz.' using errcode = '22023';
  end if;

  select data into v_post
  from public.posts
  where id = p_post_id
  for update;

  if not found then
    raise exception 'Gönderi bulunamadı.' using errcode = 'P0002';
  end if;

  v_comments := case
    when jsonb_typeof(v_post -> 'comments') = 'array' then v_post -> 'comments'
    else '[]'::jsonb
  end;

  if p_comment_index >= jsonb_array_length(v_comments) then
    raise exception 'Yorum bulunamadı.' using errcode = 'P0002';
  end if;

  v_comment := v_comments -> p_comment_index;
  if jsonb_typeof(v_comment) <> 'object' then
    raise exception 'Yorum verisi geçersiz.' using errcode = '22023';
  end if;

  v_liked_by := case
    when jsonb_typeof(v_comment -> 'likedBy') = 'array' then v_comment -> 'likedBy'
    else '[]'::jsonb
  end;

  v_liked := exists (
    select 1
    from jsonb_array_elements_text(v_liked_by) as liked(username)
    where liked.username = v_username
  );

  if v_liked then
    select coalesce(jsonb_agg(to_jsonb(l.username) order by l.username), '[]'::jsonb)
      into v_new_liked_by
    from (
      select distinct username
      from jsonb_array_elements_text(v_liked_by) as item(username)
      where username <> v_username
    ) as l;
  else
    select coalesce(jsonb_agg(to_jsonb(l.username) order by l.username), '[]'::jsonb)
      into v_new_liked_by
    from (
      select distinct username
      from (
        select username from jsonb_array_elements_text(v_liked_by) as item(username)
        union all
        select v_username
      ) as all_likes
    ) as l;
  end if;

  v_comment := jsonb_set(v_comment, '{likedBy}', v_new_liked_by, true);
  v_comments := jsonb_set(v_comments, array[p_comment_index::text], v_comment, false);

  update public.posts
  set data = jsonb_set(coalesce(data, '{}'::jsonb), '{comments}', v_comments, true)
  where id = p_post_id;

  return jsonb_build_object(
    'liked', not v_liked,
    'count', jsonb_array_length(v_new_liked_by),
    'likedBy', v_new_liked_by
  );
end;
$function$;

revoke all on function public.aurax_toggle_comment_like(text, integer) from public, anon;
grant execute on function public.aurax_toggle_comment_like(text, integer) to authenticated, service_role;

create or replace function public.aurax_toggle_post_like(p_post text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_username text;
  v_post jsonb;
  v_liked_by jsonb;
  v_new_liked_by jsonb;
  v_was_liked boolean := false;
begin
  if auth.uid() is null then
    raise exception 'Gönderi beğenmek için giriş yapmalısın.' using errcode = '28000';
  end if;

  v_username := public.aurax_base_current_username(auth.uid());
  if coalesce(v_username, '') = '' then
    raise exception 'LIBERTAG hesabı doğrulanamadı.' using errcode = '42501';
  end if;

  if p_post is null or pg_catalog.btrim(p_post) = '' or pg_catalog.length(p_post) > 160 then
    raise exception 'Gönderi bilgisi geçersiz.' using errcode = '22023';
  end if;

  select p.data
    into v_post
  from public.posts as p
  where p.id = pg_catalog.btrim(p_post)
  for update;

  if not found then
    raise exception 'Gönderi bulunamadı.' using errcode = 'P0002';
  end if;

  v_liked_by := case
    when pg_catalog.jsonb_typeof(v_post -> 'likedBy') = 'array' then v_post -> 'likedBy'
    else '[]'::jsonb
  end;

  v_was_liked := exists (
    select 1
    from pg_catalog.jsonb_array_elements_text(v_liked_by) as liked(username)
    where liked.username = v_username
  );

  if v_was_liked then
    select coalesce(
      pg_catalog.jsonb_agg(pg_catalog.to_jsonb(unique_likes.username) order by unique_likes.first_ordinality),
      '[]'::jsonb
    )
      into v_new_liked_by
    from (
      select item.username, min(item.ordinality) as first_ordinality
      from pg_catalog.jsonb_array_elements_text(v_liked_by)
        with ordinality as item(username, ordinality)
      where item.username <> v_username
      group by item.username
    ) as unique_likes;
  else
    v_new_liked_by := v_liked_by || pg_catalog.jsonb_build_array(v_username);
  end if;

  update public.posts as p
  set data = pg_catalog.jsonb_set(
    coalesce(p.data, '{}'::jsonb),
    '{likedBy}',
    v_new_liked_by,
    true
  )
  where p.id = pg_catalog.btrim(p_post);

  return pg_catalog.jsonb_build_object(
    'liked', not v_was_liked,
    'count', pg_catalog.jsonb_array_length(v_new_liked_by),
    'likedBy', v_new_liked_by
  );
end;
$function$;

revoke all on function public.aurax_toggle_post_like(text) from public, anon;
grant execute on function public.aurax_toggle_post_like(text) to authenticated, service_role;

notify pgrst, 'reload schema';

-- LIBERTAG Plus durum yorumları ve özel kalp tepkisi
-- Yalnızca oturum açmış, etkin Plus üyeleri (ve yönetici) yazabilir/tepki verebilir.
create or replace function public.aurax_status_actor_is_plus(p_uid uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    public.aurax_base_is_admin(p_uid)
    or exists (
      select 1
      from public.users u
      where u.id = public.aurax_base_current_username(p_uid)
        and coalesce(u.data ->> 'plusMember', 'false') = 'true'
        and case
          when nullif(u.data ->> 'plusUntil', '') is null then true
          when u.data ->> 'plusUntil' ~ '^[0-9]+$'
            then (u.data ->> 'plusUntil')::bigint > (extract(epoch from statement_timestamp()) * 1000)::bigint
          else false
        end
    ),
    false
  );
$$;

revoke all on function public.aurax_status_actor_is_plus(uuid) from public, anon, authenticated;

create or replace function public.aurax_toggle_status_special_heart(p_status_owner text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text;
  v_data jsonb;
  v_hearts jsonb;
  v_active boolean;
  v_exp bigint;
begin
  v_actor := public.aurax_base_current_username(auth.uid());
  if v_actor is null or v_actor = '' then
    raise exception 'LIBERTAG oturumu bulunamadı.' using errcode = '28000';
  end if;
  if not public.aurax_status_actor_is_plus(auth.uid()) then
    raise exception 'Özel kalp yalnızca LIBERTAG Plus üyelerine açıktır.' using errcode = '42501';
  end if;
  if p_status_owner is null or p_status_owner = '' or p_status_owner = v_actor then
    raise exception 'Kendi durumuna özel kalp gönderemezsin.' using errcode = '22023';
  end if;
  if not public.aurax_can_view_status(p_status_owner) then
    raise exception 'Bu durumu görmek için kullanıcıyı takip etmelisin.' using errcode = '42501';
  end if;

  select s.data into v_data
  from public.statuses s
  where s.id = p_status_owner
  for update;
  if not found then
    raise exception 'Durum bulunamadı.' using errcode = 'P0002';
  end if;

  v_exp := case
    when coalesce(v_data ->> 'expiresAt', '') ~ '^[0-9]+$' then (v_data ->> 'expiresAt')::bigint
    when coalesce(v_data ->> 'createdAt', '') ~ '^[0-9]+$' then (v_data ->> 'createdAt')::bigint + 86400000
    else 0
  end;
  if v_exp <= (extract(epoch from pg_catalog.clock_timestamp()) * 1000)::bigint then
    raise exception 'Bu durumun süresi dolmuş.' using errcode = '22023';
  end if;

  v_hearts := case
    when pg_catalog.jsonb_typeof(v_data -> 'specialHearts') = 'array' then v_data -> 'specialHearts'
    else '[]'::jsonb
  end;
  select exists (
    select 1
    from pg_catalog.jsonb_array_elements_text(v_hearts) as item(value)
    where item.value = v_actor
  ) into v_active;

  if v_active then
    select coalesce(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(item.value)), '[]'::jsonb)
      into v_hearts
    from pg_catalog.jsonb_array_elements_text(v_hearts) as item(value)
    where item.value <> v_actor;
  else
    v_hearts := v_hearts || pg_catalog.jsonb_build_array(v_actor);
  end if;

  update public.statuses
  set data = pg_catalog.jsonb_set(coalesce(data, '{}'::jsonb), '{specialHearts}', v_hearts, true),
      updated_at = pg_catalog.now()
  where id = p_status_owner;

  return pg_catalog.jsonb_build_object('active', not v_active, 'specialHearts', v_hearts);
end;
$$;

revoke all on function public.aurax_toggle_status_special_heart(text) from public, anon;
grant execute on function public.aurax_toggle_status_special_heart(text) to authenticated;

create or replace function public.aurax_add_status_comment(p_status_owner text, p_text text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text;
  v_text text;
  v_data jsonb;
  v_comments jsonb;
  v_comment jsonb;
  v_exp bigint;
  v_created_at bigint;
begin
  v_actor := public.aurax_base_current_username(auth.uid());
  if v_actor is null or v_actor = '' then
    raise exception 'LIBERTAG oturumu bulunamadı.' using errcode = '28000';
  end if;
  if not public.aurax_status_actor_is_plus(auth.uid()) then
    raise exception 'Durumlara yorum yapmak LIBERTAG Plus üyelerine özeldir.' using errcode = '42501';
  end if;
  if p_status_owner is null or p_status_owner = '' or p_status_owner = v_actor then
    raise exception 'Kendi durumuna yorum yapamazsın.' using errcode = '22023';
  end if;
  if not public.aurax_can_view_status(p_status_owner) then
    raise exception 'Bu durumu görmek için kullanıcıyı takip etmelisin.' using errcode = '42501';
  end if;

  v_text := pg_catalog.btrim(coalesce(p_text, ''));
  if pg_catalog.char_length(v_text) < 1 or pg_catalog.char_length(v_text) > 280 then
    raise exception 'Yorum 1 ile 280 karakter arasında olmalıdır.' using errcode = '22023';
  end if;

  select s.data into v_data
  from public.statuses s
  where s.id = p_status_owner
  for update;
  if not found then
    raise exception 'Durum bulunamadı.' using errcode = 'P0002';
  end if;

  v_exp := case
    when coalesce(v_data ->> 'expiresAt', '') ~ '^[0-9]+$' then (v_data ->> 'expiresAt')::bigint
    when coalesce(v_data ->> 'createdAt', '') ~ '^[0-9]+$' then (v_data ->> 'createdAt')::bigint + 86400000
    else 0
  end;
  if v_exp <= (extract(epoch from pg_catalog.clock_timestamp()) * 1000)::bigint then
    raise exception 'Bu durumun süresi dolmuş.' using errcode = '22023';
  end if;

  v_comments := case
    when pg_catalog.jsonb_typeof(v_data -> 'comments') = 'array' then v_data -> 'comments'
    else '[]'::jsonb
  end;
  if pg_catalog.jsonb_array_length(v_comments) >= 100 then
    raise exception 'Bu durum için yorum sınırına ulaşıldı.' using errcode = '22023';
  end if;

  v_created_at := (extract(epoch from pg_catalog.clock_timestamp()) * 1000)::bigint;
  v_comment := pg_catalog.jsonb_build_object(
    'id', pg_catalog.gen_random_uuid()::text,
    'author', v_actor,
    'text', v_text,
    'createdAt', v_created_at
  );
  v_comments := v_comments || pg_catalog.jsonb_build_array(v_comment);

  update public.statuses
  set data = pg_catalog.jsonb_set(coalesce(data, '{}'::jsonb), '{comments}', v_comments, true),
      updated_at = pg_catalog.now()
  where id = p_status_owner;

  return pg_catalog.jsonb_build_object('comment', v_comment, 'comments', v_comments);
end;
$$;

revoke all on function public.aurax_add_status_comment(text, text) from public, anon;
grant execute on function public.aurax_add_status_comment(text, text) to authenticated;

-- LIBERTAG: room capacity, visible room events, safe room exit/ownership transfer.
-- Normal accounts may belong to 3 rooms; active Plus accounts may belong to 5.

create or replace function public.aurax_user_room_limit(p_username text)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when coalesce(u.data ->> 'plusMember', 'false') <> 'true' then 3
    when coalesce(u.data ->> 'plusUntil', '') = '' then 5
    when u.data ->> 'plusUntil' ~ '^[0-9]{1,16}$'
      then case when (u.data ->> 'plusUntil')::bigint > (extract(epoch from statement_timestamp()) * 1000)::bigint then 5 else 3 end
    else 3
  end
  from public.users u
  where u.id = p_username
  limit 1;
$$;
revoke all on function public.aurax_user_room_limit(text) from public, anon, authenticated;

create or replace function public.aurax_my_room_capacity()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_username text;
  v_used integer;
  v_limit integer;
begin
  if auth.uid() is null then
    raise exception 'Oturum bulunamadı.' using errcode = '28000';
  end if;
  v_username := public.aurax_base_current_username(auth.uid());
  if v_username is null then
    raise exception 'LIBERTAG kullanıcı adı bulunamadı.' using errcode = '28000';
  end if;
  v_limit := coalesce(public.aurax_user_room_limit(v_username), 3);
  select count(*)::integer into v_used
  from public.rooms r
  where coalesce(r.data ->> 'deleted', 'false') <> 'true'
    and jsonb_typeof(r.data -> 'members') = 'array'
    and (r.data -> 'members') ? v_username;
  return jsonb_build_object('used', v_used, 'limit', v_limit, 'remaining', greatest(0, v_limit - v_used));
end;
$$;
revoke all on function public.aurax_my_room_capacity() from public, anon;
grant execute on function public.aurax_my_room_capacity() to authenticated;

create or replace function public.aurax_guard_room_membership_limits()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old_members jsonb := '[]'::jsonb;
  v_new_members jsonb := '[]'::jsonb;
  v_username text;
  v_other_rooms integer;
  v_limit integer;
begin
  if jsonb_typeof(new.data -> 'members') = 'array' then
    v_new_members := new.data -> 'members';
  end if;
  if tg_op = 'UPDATE' then
    if jsonb_typeof(old.data -> 'members') = 'array' then
      v_old_members := old.data -> 'members';
    end if;
  end if;
  for v_username in
    select distinct member_name
    from jsonb_array_elements_text(v_new_members) as item(member_name)
  loop
    if not (v_old_members ? v_username) then
      select count(*)::integer into v_other_rooms
      from public.rooms r
      where r.id <> new.id
        and coalesce(r.data ->> 'deleted', 'false') <> 'true'
        and jsonb_typeof(r.data -> 'members') = 'array'
        and (r.data -> 'members') ? v_username;
      v_limit := coalesce(public.aurax_user_room_limit(v_username), 3);
      if v_other_rooms >= v_limit then
        raise exception 'ROOM_LIMIT_REACHED: @% en fazla % kayıtlı odaya katılabilir.', v_username, v_limit
          using errcode = '23514';
      end if;
    end if;
  end loop;
  return new;
end;
$$;
revoke all on function public.aurax_guard_room_membership_limits() from public, anon, authenticated;
drop trigger if exists aurax_guard_room_membership_limits on public.rooms;
create trigger aurax_guard_room_membership_limits
before insert or update of data on public.rooms
for each row execute function public.aurax_guard_room_membership_limits();

create or replace function public.aurax_join_room(p_room text, p_password text)
returns boolean
language plpgsql
security definer
set search_path = 'public', 'pg_temp'
as $$
declare
  v_room_id text;
  v_room jsonb;
  v_username text;
  v_is_admin boolean;
  v_restriction jsonb;
  v_has_restriction boolean := false;
  v_until_text text;
  v_now_ms numeric := extract(epoch from clock_timestamp()) * 1000;
  v_room_count integer;
  v_room_limit integer;
begin
  if auth.uid() is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  v_username := public.aurax_base_current_username(auth.uid());
  if v_username is null then
    raise exception 'Forever username not found' using errcode = '42501';
  end if;
  if p_room is null or p_password is null or length(p_room) > 120 or length(p_password) > 256 then
    return false;
  end if;

  select r.id, r.data into v_room_id, v_room
  from public.rooms r
  where r.id = trim(p_room)
     or lower(coalesce(r.data ->> 'displayName', '')) = lower(trim(p_room))
  order by case when r.id = trim(p_room) then 0 else 1 end, r.created_at desc
  limit 1;
  if v_room_id is null or v_room is null then return false; end if;
  if coalesce(v_room ->> 'deleted', 'false') = 'true' then return false; end if;
  if v_room -> 'systemLock' ->> 'locked' = 'true'
     or v_room ->> 'systemLocked' = 'true'
     or v_room ->> 'auracellLocked' = 'true'
     or v_room ->> 'auraCellLocked' = 'true'
     or v_room -> 'auracell' ->> 'locked' = 'true'
     or v_room -> 'auraCell' ->> 'locked' = 'true'
     or v_room -> 'roomAccess' ->> 'systemLocked' = 'true'
     or (v_room -> 'roomAccess' ->> 'locked' = 'true' and coalesce(v_room -> 'roomAccess' ->> 'lockedBy', '') <> '') then
    return false;
  end if;
  if (v_room ->> 'password') is distinct from p_password then return false; end if;

  v_is_admin := public.aurax_base_is_admin(auth.uid());
  if not v_is_admin then
    if v_room -> 'roomAccess' ->> 'locked' = 'true' or v_room ->> 'locked' = 'true' then return false; end if;
    if jsonb_typeof(v_room -> 'restrictedMembers') = 'array' and (v_room -> 'restrictedMembers') ? v_username then return false; end if;

    select r.data into v_restriction from public.restrictions r where r.id = v_username;
    v_has_restriction := found;
    if not v_has_restriction then
      select u.data into v_restriction from public.users u where u.id = v_username;
      v_has_restriction := found;
    end if;
    if v_has_restriction and coalesce(v_restriction ->> 'restricted', 'false') = 'true' then
      v_until_text := nullif(v_restriction ->> 'restrictedUntil', '');
      if v_until_text is null then return false; end if;
      if v_until_text !~ '^[0-9]+([.][0-9]+)?$' then return false; end if;
      if v_until_text::numeric > v_now_ms then return false; end if;
    end if;
  end if;

  if jsonb_typeof(v_room -> 'members') = 'array' and (v_room -> 'members') ? v_username then
    return true;
  end if;

  select count(*)::integer into v_room_count
  from public.rooms r
  where coalesce(r.data ->> 'deleted', 'false') <> 'true'
    and jsonb_typeof(r.data -> 'members') = 'array'
    and (r.data -> 'members') ? v_username;
  v_room_limit := coalesce(public.aurax_user_room_limit(v_username), 3);
  if v_room_count >= v_room_limit then
    raise exception 'ROOM_LIMIT_REACHED: Normal hesaplar 3, Plus üyeleri 5 kayıtlı odaya katılabilir.'
      using errcode = '23514';
  end if;

  update public.rooms r
  set data = jsonb_set(
    coalesce(r.data, '{}'::jsonb),
    '{members}',
    case when jsonb_typeof(r.data -> 'members') = 'array'
         then coalesce(r.data -> 'members', '[]'::jsonb) || jsonb_build_array(v_username)
         else jsonb_build_array(v_username)
    end,
    true
  )
  where r.id = v_room_id;
  return found;
end;
$$;

create or replace function public.aurax_room_add_member(p_room text, p_username text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text;
  v_room jsonb;
  v_members jsonb;
  v_messages jsonb;
  v_event jsonb;
  v_count integer;
  v_limit integer;
  v_now bigint := (extract(epoch from pg_catalog.clock_timestamp()) * 1000)::bigint;
begin
  v_actor := public.aurax_base_current_username(auth.uid());
  if v_actor is null or v_actor = '' then
    raise exception 'LIBERTAG oturumu bulunamadı.' using errcode = '28000';
  end if;
  if p_room is null or p_username is null or p_username = '' or p_username = v_actor then
    raise exception 'Geçersiz oda veya kullanıcı.' using errcode = '22023';
  end if;
  select r.data into v_room from public.rooms r where r.id = p_room for update;
  if not found then raise exception 'Oda bulunamadı.' using errcode = 'P0002'; end if;
  if not public.aurax_room_is_manager(v_room) then
    raise exception 'Bu işlem yalnızca oda yöneticilerine açıktır.' using errcode = '42501';
  end if;
  if coalesce(v_room ->> 'deleted', 'false') = 'true' then
    raise exception 'Bu oda artık etkin değil.' using errcode = '22023';
  end if;
  if not exists (select 1 from public.users u where u.id = p_username) then
    raise exception 'Kullanıcı bulunamadı.' using errcode = 'P0002';
  end if;
  v_members := case when jsonb_typeof(v_room -> 'members') = 'array' then v_room -> 'members' else '[]'::jsonb end;
  if v_members ? p_username then
    return jsonb_build_object('added', false, 'members', v_members);
  end if;
  select count(*)::integer into v_count
  from public.rooms r
  where r.id <> p_room
    and coalesce(r.data ->> 'deleted', 'false') <> 'true'
    and jsonb_typeof(r.data -> 'members') = 'array'
    and (r.data -> 'members') ? p_username;
  v_limit := coalesce(public.aurax_user_room_limit(p_username), 3);
  if v_count >= v_limit then
    raise exception 'ROOM_LIMIT_REACHED: @% zaten % kayıtlı odada. Yeni oda için oda sınırına ulaşmış.', p_username, v_limit
      using errcode = '23514';
  end if;
  v_members := v_members || jsonb_build_array(p_username);
  v_messages := case when jsonb_typeof(v_room -> 'messages') = 'array' then v_room -> 'messages' else '[]'::jsonb end;
  v_event := jsonb_build_object(
    'id', 'room_event_' || pg_catalog.gen_random_uuid()::text,
    'author', v_actor,
    'text', '@' || p_username || ' odaya eklendi.',
    'timestamp', v_now,
    'systemEvent', true,
    'eventType', 'member_added'
  );
  v_messages := v_messages || jsonb_build_array(v_event);
  update public.rooms
  set data = pg_catalog.jsonb_set(
    pg_catalog.jsonb_set(coalesce(data, '{}'::jsonb), '{members}', v_members, true),
    '{messages}', v_messages, true
  ),
  updated_at = pg_catalog.now()
  where id = p_room;
  return jsonb_build_object('added', true, 'members', v_members, 'event', v_event);
end;
$$;

create or replace function public.aurax_set_room_admin(p_room text, p_username text, p_enabled boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text;
  v_room jsonb;
  v_admins jsonb;
  v_members jsonb;
  v_messages jsonb;
  v_event jsonb;
  v_is_admin boolean;
  v_event_text text;
  v_now bigint := (extract(epoch from pg_catalog.clock_timestamp()) * 1000)::bigint;
begin
  v_actor := public.aurax_base_current_username(auth.uid());
  if v_actor is null or v_actor = '' then
    raise exception 'LIBERTAG oturumu bulunamadı.' using errcode = '28000';
  end if;
  if p_room is null or p_username is null or p_username = '' then
    raise exception 'Geçersiz oda veya kullanıcı.' using errcode = '22023';
  end if;
  select r.data into v_room from public.rooms r where r.id = p_room for update;
  if not found then raise exception 'Oda bulunamadı.' using errcode = 'P0002'; end if;
  if not public.aurax_room_is_manager(v_room) then
    raise exception 'Bu işlem yalnızca oda yöneticilerine açıktır.' using errcode = '42501';
  end if;
  if coalesce(v_room ->> 'deleted', 'false') = 'true' then
    raise exception 'Bu oda artık etkin değil.' using errcode = '22023';
  end if;
  v_members := case when jsonb_typeof(v_room -> 'members') = 'array' then v_room -> 'members' else '[]'::jsonb end;
  if not (v_members ? p_username) then
    raise exception 'Bu kullanıcı odanın üyesi değil.' using errcode = '22023';
  end if;
  if coalesce(v_room ->> 'admin', '') = p_username and not coalesce(p_enabled, false) then
    raise exception 'Oda kurucusunun yöneticiliği kaldırılamaz.' using errcode = '42501';
  end if;
  v_admins := case when jsonb_typeof(v_room -> 'admins') = 'array' then v_room -> 'admins' else '[]'::jsonb end;
  v_is_admin := v_admins ? p_username;
  if coalesce(p_enabled, false) = v_is_admin then
    return jsonb_build_object('changed', false, 'admins', v_admins);
  end if;
  if coalesce(p_enabled, false) then
    v_admins := v_admins || jsonb_build_array(p_username);
    v_event_text := '@' || p_username || ' artık odanın yöneticisi.';
  else
    select coalesce(jsonb_agg(pg_catalog.to_jsonb(item.value)), '[]'::jsonb)
      into v_admins
    from pg_catalog.jsonb_array_elements_text(v_admins) as item(value)
    where item.value <> p_username;
    v_event_text := '@' || p_username || ' yöneticilik görevinden çıkarıldı.';
  end if;
  v_messages := case when jsonb_typeof(v_room -> 'messages') = 'array' then v_room -> 'messages' else '[]'::jsonb end;
  v_event := jsonb_build_object(
    'id', 'room_event_' || pg_catalog.gen_random_uuid()::text,
    'author', v_actor,
    'text', v_event_text,
    'timestamp', v_now,
    'systemEvent', true,
    'eventType', case when coalesce(p_enabled, false) then 'admin_promoted' else 'admin_demoted' end,
    'targetUsername', p_username
  );
  v_messages := v_messages || jsonb_build_array(v_event);
  update public.rooms
  set data = pg_catalog.jsonb_set(
    pg_catalog.jsonb_set(coalesce(data, '{}'::jsonb), '{admins}', v_admins, true),
    '{messages}', v_messages, true
  ),
  updated_at = pg_catalog.now()
  where id = p_room;
  return jsonb_build_object('changed', true, 'admins', v_admins, 'event', v_event);
end;
$$;

create or replace function public.aurax_leave_room(p_room text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text;
  v_room jsonb;
  v_members jsonb;
  v_admins jsonb;
  v_new_members jsonb;
  v_new_admins jsonb;
  v_new_owner text;
  v_new_owner_uid text;
  v_is_owner boolean;
  v_messages jsonb;
  v_event jsonb;
  v_now bigint := (extract(epoch from pg_catalog.clock_timestamp()) * 1000)::bigint;
begin
  v_actor := public.aurax_base_current_username(auth.uid());
  if v_actor is null or v_actor = '' then
    raise exception 'LIBERTAG oturumu bulunamadı.' using errcode = '28000';
  end if;
  if p_room is null or p_room = '' then
    raise exception 'Oda belirtilmedi.' using errcode = '22023';
  end if;
  select r.data into v_room from public.rooms r where r.id = p_room for update;
  if not found then raise exception 'Oda bulunamadı.' using errcode = 'P0002'; end if;
  v_members := case when jsonb_typeof(v_room -> 'members') = 'array' then v_room -> 'members' else '[]'::jsonb end;
  v_admins := case when jsonb_typeof(v_room -> 'admins') = 'array' then v_room -> 'admins' else '[]'::jsonb end;
  v_is_owner := coalesce(v_room ->> 'admin', '') = v_actor
    or coalesce(v_room ->> 'ownerUid', '') = auth.uid()::text;
  if not (v_members ? v_actor) and not (v_admins ? v_actor) and not v_is_owner then
    raise exception 'Bu odanın üyesi değilsin.' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(pg_catalog.to_jsonb(item.value) order by item.ordinality), '[]'::jsonb)
    into v_new_members
  from pg_catalog.jsonb_array_elements_text(v_members) with ordinality as item(value, ordinality)
  where item.value <> v_actor;
  select coalesce(jsonb_agg(pg_catalog.to_jsonb(item.value) order by item.ordinality), '[]'::jsonb)
    into v_new_admins
  from pg_catalog.jsonb_array_elements_text(v_admins) with ordinality as item(value, ordinality)
  where item.value <> v_actor;

  v_messages := case
    when jsonb_typeof(v_room -> 'messages') = 'array' then v_room -> 'messages'
    else '[]'::jsonb
  end;
  v_event := jsonb_build_object(
    'id', 'room_event_' || pg_catalog.gen_random_uuid()::text,
    'author', v_actor,
    'text', '@' || v_actor || ' odadan ayrıldı.',
    'timestamp', v_now,
    'systemEvent', true,
    'eventType', 'member_left',
    'targetUsername', v_actor
  );
  v_messages := v_messages || jsonb_build_array(v_event);

  if v_is_owner then
    select item.value into v_new_owner
    from pg_catalog.jsonb_array_elements_text(v_new_admins) with ordinality as item(value, ordinality)
    where v_new_members ? item.value
    order by item.ordinality
    limit 1;
    if v_new_owner is null then
      select item.value into v_new_owner
      from pg_catalog.jsonb_array_elements_text(v_new_members) with ordinality as item(value, ordinality)
      order by item.ordinality
      limit 1;
    end if;
    if v_new_owner is null then
      raise exception 'Odada senden başka üye yok. Yalnızca odayı tamamen silebilir veya önce bir üyeyi ekleyebilirsin.'
        using errcode = '23514';
    end if;
    select nullif(u.data ->> 'authUid', '') into v_new_owner_uid
    from public.users u where u.id = v_new_owner limit 1;
    update public.rooms
    set data = (
      pg_catalog.jsonb_set(
        pg_catalog.jsonb_set(
          pg_catalog.jsonb_set(
            pg_catalog.jsonb_set(
              pg_catalog.jsonb_set(coalesce(data, '{}'::jsonb), '{members}', v_new_members, true),
              '{admins}', v_new_admins, true
            ),
            '{admin}', pg_catalog.to_jsonb(v_new_owner), true
          ),
          '{owner}', pg_catalog.to_jsonb(v_new_owner), true
        ),
        '{ownerUid}', coalesce(pg_catalog.to_jsonb(v_new_owner_uid), 'null'::jsonb), true
      )
      || jsonb_build_object('ownerId', v_new_owner_uid, 'messages', v_messages)
    ),
    updated_at = pg_catalog.now()
    where id = p_room;
    return jsonb_build_object('left', true, 'ownerTransferred', true, 'newOwner', v_new_owner, 'event', v_event);
  end if;

  update public.rooms
  set data = pg_catalog.jsonb_set(
      pg_catalog.jsonb_set(
        pg_catalog.jsonb_set(coalesce(data, '{}'::jsonb), '{members}', v_new_members, true),
        '{admins}', v_new_admins, true
      ),
      '{messages}', v_messages, true
    ),
    updated_at = pg_catalog.now()
  where id = p_room;
  return jsonb_build_object('left', true, 'ownerTransferred', false, 'event', v_event);
end;
$$;

revoke all on function public.aurax_room_add_member(text, text) from public, anon;
revoke all on function public.aurax_set_room_admin(text, text, boolean) from public, anon;
revoke all on function public.aurax_leave_room(text) from public, anon;
grant execute on function public.aurax_room_add_member(text, text) to authenticated;
grant execute on function public.aurax_set_room_admin(text, text, boolean) to authenticated;
grant execute on function public.aurax_leave_room(text) to authenticated;
notify pgrst, 'reload schema';
