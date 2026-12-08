create or replace function private.notify_symptom_break() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  project_url text;
  webhook_secret text;
  sent_at text;
  signature text;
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

  sent_at := floor(extract(epoch from clock_timestamp()))::bigint::text;
  -- pg_net queues headers in a database table. Keep the reusable secret in
  -- Vault and send a short-lived signature bound to the saved check-in ID.
  signature := encode(extensions.hmac(new.id::text || '.' || sent_at, webhook_secret, 'sha256'), 'hex');

  perform net.http_post(
    url := rtrim(project_url, '/') || '/functions/v1/notify-symptom-break',
    body := jsonb_build_object('check_in_id', new.id),
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'x-steady-webhook-timestamp', sent_at,
                                  'x-steady-webhook-signature', signature),
    timeout_milliseconds := 15000
  );
  return new;
exception when others then
  raise warning 'Could not queue symptom-break push: SQLSTATE %', sqlstate;
  return new;
end
$$;
