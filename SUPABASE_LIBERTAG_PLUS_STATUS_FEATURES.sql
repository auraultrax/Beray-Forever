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

revoke all on function public.aurax_status_actor_is_plus(uuid) from public, anon;
grant execute on function public.aurax_status_actor_is_plus(uuid) to authenticated;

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
