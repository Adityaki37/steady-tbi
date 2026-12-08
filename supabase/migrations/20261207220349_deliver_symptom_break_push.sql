-- pg_net is available on Supabase. The plain Postgres policy harness has no network extension.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_net') then
    create extension if not exists pg_net with schema extensions;
    -- Only the database worker and privileged operators should see queued webhook headers.
    revoke all on net.http_request_queue, net._http_response from public, anon, authenticated;
  end if;
end
$$;

create or replace function private.notify_symptom_break() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  project_url text;
  webhook_secret text;
begin
  if new.category is distinct from 'symptom_break'
     or to_regclass('vault.decrypted_secrets') is null
     or to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is null then
    return new;
  end if;

  select decrypted_secret into project_url
    from vault.decrypted_secrets where name = 'steady_project_url';
  select decrypted_secret into webhook_secret
    from vault.decrypted_secrets where name = 'steady_symptom_break_webhook_secret';
  if nullif(project_url, '') is null or nullif(webhook_secret, '') is null then
    return new;
  end if;

  perform net.http_post(
    url := rtrim(project_url, '/') || '/functions/v1/notify-symptom-break',
    body := jsonb_build_object('check_in_id', new.id),
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'x-steady-webhook-secret', webhook_secret),
    timeout_milliseconds := 15000
  );
  return new;
exception when others then
  raise warning 'Could not queue symptom-break push: SQLSTATE %', sqlstate;
  return new;
end
$$;
