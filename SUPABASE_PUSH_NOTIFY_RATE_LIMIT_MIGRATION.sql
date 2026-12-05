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
