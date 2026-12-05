-- Forever security hardening migration
-- Apply in Supabase SQL Editor AFTER SUPABASE_TUM_KURULUM.sql.
-- Back up the project first. This migration preserves application tables/data.
-- It does not and cannot guarantee "100% security".

begin;

-- 1) Prevent self-service privilege escalation through public.users.data.
-- The existing users UPDATE policy allows a user to update their own JSONB row.
-- This trigger keeps privileged identity/role fields immutable for non-admins.
create or replace function public.aurax_guard_user_privilege_fields()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_is_admin boolean := false;
  v_key text;
  v_provider text := lower(coalesce(auth.jwt() -> 'app_metadata' ->> 'provider', ''));
  v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  v_protected text[] := array[
    'role','sysAdmin','sysAdminCodeHash','verified','special','plus','isPlus','plusMember',
    'plusGrantedAt','plusGrantedBy','banned','bannedAt','bannedBy','restricted','isAdmin','admin','authUid','authEmail',
    'googleUid','googleEmail','appleUid','appleEmail'
  ];
begin
  -- SQL Editor / trusted service-role maintenance has no end-user auth.uid().
  if v_uid is null then
    return new;
  end if;

  v_is_admin := public.aurax_base_is_admin(v_uid);

  if tg_op = 'INSERT' then
    if v_is_admin then return new; end if;
    if coalesce(new.data ->> 'authUid','') <> v_uid::text then
      raise exception 'Kullanıcı yalnızca kendi Auth kimliğiyle profil oluşturabilir.'
        using errcode = '42501';
    end if;
    if v_email <> ''
       and lower(coalesce(new.data ->> 'authEmail','')) <> v_email then
      raise exception 'Profil e-postası doğrulanmış oturum e-postasıyla eşleşmelidir.'
        using errcode = '42501';
    end if;
    if lower(coalesce(new.data ->> 'role','user')) not in ('','user','member') then
      raise exception 'Yönetici rolü kullanıcı tarafından atanamaz.' using errcode = '42501';
    end if;

    foreach v_key in array v_protected loop
      if v_key in ('role','authUid','authEmail') then
        continue;
      end if;

      -- During normal OAuth signup, permit only the caller's own provider identity
      -- and the exact verified email present in their signed JWT.
      if v_key = 'googleUid'
         and v_provider = 'google'
         and new.data ->> 'googleUid' = v_uid::text then
        continue;
      end if;
      if v_key = 'googleEmail'
         and v_provider = 'google'
         and v_email <> ''
         and lower(coalesce(new.data ->> 'googleEmail','')) = v_email then
        continue;
      end if;
      if v_key = 'appleUid'
         and v_provider = 'apple'
         and new.data ->> 'appleUid' = v_uid::text then
        continue;
      end if;
      if v_key = 'appleEmail'
         and v_provider = 'apple'
         and v_email <> ''
         and lower(coalesce(new.data ->> 'appleEmail','')) = v_email then
        continue;
      end if;

      if new.data ? v_key
         and lower(coalesce(new.data ->> v_key,'')) not in ('','false','null') then
        raise exception 'Korunan hesap alanı kullanıcı tarafından atanamaz: %', v_key
          using errcode = '42501';
      end if;
    end loop;
    return new;
  end if;

  if not v_is_admin then
    if coalesce(old.data ->> 'authUid','') <> v_uid::text
       or coalesce(new.data ->> 'authUid','') <> v_uid::text then
      raise exception 'Başka bir hesabın kimliği değiştirilemez.' using errcode = '42501';
    end if;
    foreach v_key in array v_protected loop
      if (old.data -> v_key) is distinct from (new.data -> v_key) then
        raise exception 'Korunan hesap alanı değiştirilemez: %', v_key
          using errcode = '42501';
      end if;
    end loop;
  end if;
  return new;
end;
$$;

drop trigger if exists aurax_guard_user_privilege_fields on public.users;
create trigger aurax_guard_user_privilege_fields
before insert or update on public.users
for each row execute function public.aurax_guard_user_privilege_fields();

-- 2) A reusable identity predicate for private user-owned rows.
-- It trusts auth.uid() or the username resolved from the authenticated account link,
-- never an arbitrary username supplied as the only identity proof.
create or replace function public.aurax_is_private_row_owner(p_data jsonb)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null and (
    coalesce(p_data ->> 'authUid','') = auth.uid()::text
    or coalesce(p_data ->> 'uid','') = auth.uid()::text
    or coalesce(p_data ->> 'userId','') = auth.uid()::text
    or coalesce(p_data ->> 'ownerId','') = auth.uid()::text
    or (
      public.aurax_base_current_username(auth.uid()) is not null
      and (
        coalesce(p_data ->> 'username','') = public.aurax_base_current_username(auth.uid())
        or coalesce(p_data ->> 'recipient','') = public.aurax_base_current_username(auth.uid())
        or coalesce(p_data ->> 'sender','') = public.aurax_base_current_username(auth.uid())
        or coalesce(p_data ->> 'to','') = public.aurax_base_current_username(auth.uid())
        or coalesce(p_data ->> 'from','') = public.aurax_base_current_username(auth.uid())
        or coalesce(p_data ->> 'user','') = public.aurax_base_current_username(auth.uid())
        or coalesce(p_data ->> 'author','') = public.aurax_base_current_username(auth.uid())
        or coalesce(p_data ->> 'owner','') = public.aurax_base_current_username(auth.uid())
      )
    )
  );
$$;
revoke all on function public.aurax_is_private_row_owner(jsonb) from public, anon;
grant execute on function public.aurax_is_private_row_owner(jsonb) to authenticated;

-- 3) Remove the overly broad "all authenticated users can SELECT" policies
-- from private tables, then replace them with participant/owner/admin policies.
do $$
declare
  t text;
  p record;
  private_tables text[] := array[
    'notifications','messages','direct_messages','reports',
    'push_tokens','user_settings','blocks'
  ];
begin
  foreach t in array private_tables loop
    if to_regclass(format('public.%I',t)) is null then continue; end if;

    for p in
      select policyname from pg_policies
      where schemaname = 'public' and tablename = t
    loop
      execute format('drop policy if exists %I on public.%I', p.policyname, t);
    end loop;

    execute format('revoke all on table public.%I from anon, public', t);
    execute format('grant select, insert, update, delete on table public.%I to authenticated', t);
  end loop;
end $$;

-- Notifications: only the recipient (or admin) can read/update/delete.
drop policy if exists forever_notifications_select_owner on public.notifications;
create policy forever_notifications_select_owner on public.notifications
for select to authenticated
using (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()));

drop policy if exists forever_notifications_insert_owner on public.notifications;
create policy forever_notifications_insert_owner on public.notifications
for insert to authenticated
with check (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()));

drop policy if exists forever_notifications_update_owner on public.notifications;
create policy forever_notifications_update_owner on public.notifications
for update to authenticated
using (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()))
with check (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()));

drop policy if exists forever_notifications_delete_owner on public.notifications;
create policy forever_notifications_delete_owner on public.notifications
for delete to authenticated
using (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()));

-- Private messages: only sender/recipient participants (or admin) can access.
do $$
declare t text;
begin
  foreach t in array array['messages','direct_messages'] loop
    if to_regclass(format('public.%I',t)) is null then continue; end if;
    execute format('drop policy if exists forever_%I_select_participant on public.%I',t,t);
    execute format(
      'create policy forever_%I_select_participant on public.%I for select to authenticated using (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()))',
      t,t
    );
    execute format('drop policy if exists forever_%I_insert_sender on public.%I',t,t);
    execute format(
      'create policy forever_%I_insert_sender on public.%I for insert to authenticated with check (public.aurax_base_is_admin(auth.uid()) or ((coalesce(data->>''senderId'','''') = auth.uid()::text) or (public.aurax_base_current_username(auth.uid()) is not null and coalesce(data->>''sender'','''') = public.aurax_base_current_username(auth.uid()))))',
      t,t
    );
    execute format('drop policy if exists forever_%I_update_participant on public.%I',t,t);
    execute format(
      'create policy forever_%I_update_participant on public.%I for update to authenticated using (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid())) with check (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()))',
      t,t
    );
    execute format('drop policy if exists forever_%I_delete_participant on public.%I',t,t);
    execute format(
      'create policy forever_%I_delete_participant on public.%I for delete to authenticated using (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()))',
      t,t
    );
  end loop;
end $$;

-- Reports contain sensitive user-generated allegations. Users can submit reports,
-- but only administrators can read/manage the report queue.
drop policy if exists forever_reports_admin_select on public.reports;
create policy forever_reports_admin_select on public.reports
for select to authenticated using (public.aurax_base_is_admin(auth.uid()));

drop policy if exists forever_reports_insert_authenticated on public.reports;
create policy forever_reports_insert_authenticated on public.reports
for insert to authenticated
with check (
  auth.uid() is not null
  and (
    coalesce(data ->> 'reporterUid','') = auth.uid()::text
    or coalesce(data ->> 'authUid','') = auth.uid()::text
    or coalesce(data ->> 'reporter','') = public.aurax_base_current_username(auth.uid())
  )
);

drop policy if exists forever_reports_admin_update on public.reports;
create policy forever_reports_admin_update on public.reports
for update to authenticated using (public.aurax_base_is_admin(auth.uid()))
with check (public.aurax_base_is_admin(auth.uid()));

drop policy if exists forever_reports_admin_delete on public.reports;
create policy forever_reports_admin_delete on public.reports
for delete to authenticated using (public.aurax_base_is_admin(auth.uid()));

-- Push tokens, settings and blocks are private to the account owner.
do $$
declare t text;
begin
  foreach t in array array['push_tokens','user_settings','blocks'] loop
    if to_regclass(format('public.%I',t)) is null then continue; end if;
    execute format('drop policy if exists forever_%I_select_owner on public.%I',t,t);
    execute format('create policy forever_%I_select_owner on public.%I for select to authenticated using (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()))',t,t);
    execute format('drop policy if exists forever_%I_insert_owner on public.%I',t,t);
    execute format('create policy forever_%I_insert_owner on public.%I for insert to authenticated with check (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()))',t,t);
    execute format('drop policy if exists forever_%I_update_owner on public.%I',t,t);
    execute format('create policy forever_%I_update_owner on public.%I for update to authenticated using (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid())) with check (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()))',t,t);
    execute format('drop policy if exists forever_%I_delete_owner on public.%I',t,t);
    execute format('create policy forever_%I_delete_owner on public.%I for delete to authenticated using (public.aurax_is_private_row_owner(data) or public.aurax_base_is_admin(auth.uid()))',t,t);
  end loop;
end $$;

-- 4) Harden the public username lookup: it must not disclose whether an account exists
-- to anonymous callers. Existing username-login Edge Function uses service_role.
revoke all on function public.aurax_username_available(text) from public, anon;
grant execute on function public.aurax_username_available(text) to authenticated, service_role;


-- 5) Atomic rate-limit storage for public pre-auth Edge Functions.
create table if not exists public.auth_rate_limits (
  key_hash text primary key
    check (key_hash ~ '^[0-9a-f]{64}$'),
  window_started_at timestamptz not null default now(),
  attempts integer not null default 0 check (attempts >= 0),
  updated_at timestamptz not null default now()
);

alter table public.auth_rate_limits enable row level security;
revoke all on table public.auth_rate_limits from public, anon, authenticated;
grant select, insert, update, delete on table public.auth_rate_limits to service_role;

create or replace function public.aurax_consume_rate_limit(
  p_key_hash text,
  p_max_attempts integer default 10,
  p_window_seconds integer default 900
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_attempts integer;
  v_started timestamptz;
  v_now timestamptz := clock_timestamp();
  v_window integer := greatest(60, least(coalesce(p_window_seconds, 900), 86400));
  v_max integer := greatest(1, least(coalesce(p_max_attempts, 10), 500));
begin
  if p_key_hash is null or p_key_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'Invalid rate-limit key.' using errcode = '22023';
  end if;

  insert into public.auth_rate_limits(key_hash, window_started_at, attempts, updated_at)
  values (p_key_hash, v_now, 1, v_now)
  on conflict (key_hash) do update
    set window_started_at = case
          when public.auth_rate_limits.window_started_at <= v_now - make_interval(secs => v_window)
          then v_now else public.auth_rate_limits.window_started_at end,
        attempts = case
          when public.auth_rate_limits.window_started_at <= v_now - make_interval(secs => v_window)
          then 1 else public.auth_rate_limits.attempts + 1 end,
        updated_at = v_now
  returning attempts, window_started_at into v_attempts, v_started;

  return jsonb_build_object(
    'allowed', v_attempts <= v_max,
    'remaining', greatest(0, v_max - v_attempts),
    'retry_after_seconds',
      greatest(0, ceil(extract(epoch from (v_started + make_interval(secs => v_window) - v_now)))::integer)
  );
end;
$function$;

revoke all on function public.aurax_consume_rate_limit(text, integer, integer)
  from public, anon, authenticated;
grant execute on function public.aurax_consume_rate_limit(text, integer, integer)
  to service_role;

notify pgrst, 'reload schema';
commit;

-- AFTER APPLYING:
-- 1. Test two ordinary accounts: neither can read the other's messages/notifications.
-- 2. Try changing your own users.data.role to 'admin': it must fail.
-- 3. Confirm admin can still read reports and manage restrictions.
-- 4. Test signup, profile edit, DM send/read, notifications, push token registration.
-- 5. Review Storage bucket policies separately; this migration does not modify Storage.
