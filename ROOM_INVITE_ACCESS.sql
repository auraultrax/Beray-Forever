-- Forever room access correction.
-- Room entry remains protected by the existing aurax_join_room(text, text)
-- RPC: the user must supply both the room name and its password.
-- The one-argument passwordless invite-token RPC is no longer used.
-- This migration only adds shared Plus room decorations.

begin;

drop function if exists public.aurax_join_room(text);

create or replace function public.aurax_set_room_decoration(p_room text, p_decoration text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_username text;
begin
  if auth.uid() is null or not public.aurax_base_is_plus_user(auth.uid()) then
    raise exception 'Forever Plus membership required.' using errcode = '42501';
  end if;

  if p_room is null or length(p_room) > 120 or p_decoration is null
     or p_decoration not in ('', 'party', 'grass', 'neon') then
    raise exception 'Invalid room decoration.' using errcode = '22023';
  end if;

  v_username := public.aurax_base_current_username(auth.uid());
  if v_username is null then
    raise exception 'Forever username not found.' using errcode = '42501';
  end if;

  update public.rooms r
  set data = jsonb_set(
    coalesce(r.data, '{}'::jsonb),
    '{decoration}',
    to_jsonb(p_decoration),
    true
  )
  where r.id = p_room
    and jsonb_typeof(r.data -> 'members') = 'array'
    and (r.data -> 'members') ? v_username
    and coalesce(r.data ->> 'deleted', 'false') <> 'true';

  return found;
end;
$$;

revoke all on function public.aurax_set_room_decoration(text, text) from public, anon;
grant execute on function public.aurax_set_room_decoration(text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
