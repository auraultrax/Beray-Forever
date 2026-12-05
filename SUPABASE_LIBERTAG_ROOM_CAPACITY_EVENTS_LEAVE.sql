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
