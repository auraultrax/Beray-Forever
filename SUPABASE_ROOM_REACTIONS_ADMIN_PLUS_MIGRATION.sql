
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
