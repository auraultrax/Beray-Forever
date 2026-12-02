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
