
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
