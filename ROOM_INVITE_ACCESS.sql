-- Forever passwordless room joining through a room invite link or room code.
-- Existing membership, room locks, system locks and account restrictions remain enforced.
begin;
drop function if exists public.aurax_join_room(text);
create function public.aurax_join_room(p_room text)
returns text
language plpgsql
security definer
set search_path = ''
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
  if p_room is null or p_room !~ '^[a-f0-9]{32}
    return null;
  end if;

  select r.id, r.data into v_room_id, v_room
  from public.rooms r
  where r.data ->> 'inviteToken' = p_room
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
    return v_room_id;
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
  if found then return v_room_id; else return null; end if;
end;
$$; then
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
revoke all on function public.aurax_join_room(text) from public, anon;
grant execute on function public.aurax_join_room(text) to authenticated;
notify pgrst, 'reload schema';
commit;
