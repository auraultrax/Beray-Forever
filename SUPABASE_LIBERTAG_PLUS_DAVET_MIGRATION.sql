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
