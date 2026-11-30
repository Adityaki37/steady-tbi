-- Combine physicians with clinicians without widening existing grants.
-- Apply before distributing the updated app, then redeploy demo-signup.
begin;
lock table public.circle_members, public.circle_invitations, public.circle_permissions in share row exclusive mode;

-- Use the intersection when both roles had grants. Missing grants deny access.
insert into public.circle_permissions(circle_id, role, kind, can_read, can_add, can_edit, can_delete)
select c.id, 'clinician', k,
  coalesce(a.can_read, false) and coalesce(b.can_read, false),
  coalesce(a.can_add, false) and coalesce(b.can_add, false),
  coalesce(a.can_edit, false) and coalesce(b.can_edit, false),
  coalesce(a.can_delete, false) and coalesce(b.can_delete, false)
from public.circles c
cross join unnest(array['symptoms','observations','notes','attachments']) k
left join public.circle_permissions a on a.circle_id=c.id and a.role='clinician' and a.kind=k
left join public.circle_permissions b on b.circle_id=c.id and b.role='physician' and b.kind=k
on conflict (circle_id, role, kind) do update set
  can_read=excluded.can_read, can_add=excluded.can_add,
  can_edit=excluded.can_edit, can_delete=excluded.can_delete;
delete from public.circle_permissions where role='physician';
update public.circle_members set role='clinician' where role='physician';
update public.circle_invitations set role='clinician' where role='physician';
update auth.users set raw_user_meta_data=jsonb_set(raw_user_meta_data, '{steady_role}', '"clinician"'::jsonb)
where raw_user_meta_data ->> 'steady_role' = 'physician';

alter table public.circle_members drop constraint circle_members_role_check,
  add constraint circle_members_role_check check (role in ('caregiver','clinician'));
alter table public.circle_invitations drop constraint circle_invitations_role_check,
  add constraint circle_invitations_role_check check (role in ('caregiver','clinician'));
alter table public.circle_permissions drop constraint circle_permissions_role_check,
  add constraint circle_permissions_role_check check (role in ('caregiver','clinician'));

create or replace function private.create_circle(n text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare c uuid;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  insert into public.circles(owner_id,name) values(auth.uid(),n) returning id into c;
  insert into public.circle_permissions(circle_id,role,kind,can_read,can_add,can_edit,can_delete)
  select c,r,k,
    (r='caregiver' and k='observations') or (r = 'clinician'),
    (r='caregiver' and k='observations') or (r = 'clinician' and k='notes'),
    (r='caregiver' and k='observations') or (r = 'clinician' and k='notes'),
    (r='caregiver' and k='observations') or (r = 'clinician' and k='notes')
  from unnest(array['caregiver','clinician']) r cross join unnest(array['symptoms','observations','notes','attachments']) k;
  return c;
end $$;

create or replace function private.invite(c uuid, recipient text, r text) returns text
language plpgsql security definer set search_path = '' as $$
declare token text;
begin
  if r = 'physician' then r := 'clinician'; end if;
  if not private.is_owner(c) then raise exception 'Only survivor can invite' using errcode = '42501'; end if;
  if r not in ('caregiver','clinician') or recipient is null or recipient !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then raise exception 'Invalid invitation'; end if;
  token := gen_random_uuid()::text || gen_random_uuid()::text;
  insert into public.circle_invitations(circle_id,recipient_email,recipient_user_id,role,token_hash)
  values(c, lower(btrim(recipient)), (select u.id from auth.users u where lower(u.email)=lower(btrim(recipient)) limit 1), r, encode(sha256(convert_to(token,'UTF8')),'hex'));
  return token; -- returned once to owner; owner shares explicitly, no automatic email
end $$;

create or replace function private.create_invite_code(c uuid, r text, name text, details text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  -- 31 symbols with no 0/O, 1/I/L look-alikes: 31^8 is about 8.5e11 codes.
  alphabet constant text := '23456789ABCDEFGHJKMNPQRSTUVWXYZ';
  bytes bytea;
  code text := '';
  b int;
  i int;
  tries int := 0;
begin
  if r = 'physician' then r := 'clinician'; end if;
  if not private.is_owner(c) then raise exception 'Only the survivor can add people' using errcode = '42501'; end if;
  if r not in ('caregiver', 'clinician') then raise exception 'Choose caregiver or clinician'; end if;
  if name is null or char_length(btrim(name)) not between 1 and 80 then raise exception 'Enter a name of 1 to 80 characters'; end if;
  if details is not null and char_length(btrim(details)) > 80 then raise exception 'Use up to 80 characters for the detail'; end if;
  loop
    code := '';
    -- Random bytes from UUIDv4s, skipping the version/variant bytes (6 and 8),
    -- with rejection sampling so every symbol is equally likely.
    while char_length(code) < 8 loop
      bytes := decode(replace(gen_random_uuid()::text, '-', ''), 'hex');
      for i in 0..15 loop
        continue when i in (6, 8);
        b := get_byte(bytes, i);
        continue when b >= 248; -- 248 = 8 * 31
        code := code || substr(alphabet, b % 31 + 1, 1);
        exit when char_length(code) = 8;
      end loop;
    end loop;
    exit when not exists (select 1 from public.circle_invitations where token_hash = private.invite_code_hash(code));
    tries := tries + 1;
    if tries > 5 then raise exception 'Could not make a unique code, try again'; end if;
  end loop;
  insert into public.circle_invitations(circle_id, recipient_email, role, token_hash, expires_at,
                                        recipient_name, recipient_details, is_code)
  values (c, null, r, private.invite_code_hash(code), now() + interval '3 days',
          btrim(name), nullif(btrim(coalesce(details, '')), ''), true);
  return substr(code, 1, 4) || '-' || substr(code, 5, 4); -- shown once to the survivor
end $$;

create or replace function private.accept_invite_code(code text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  invitation public.circle_invitations;
  account_role text;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if (select count(*) from private.invite_code_attempts
      where user_id = auth.uid() and attempted_at > now() - interval '1 hour') >= 10 then
    raise exception 'Too many tries. Wait an hour, then try again.' using errcode = '42501';
  end if;
  select * into invitation from public.circle_invitations
    where token_hash = private.invite_code_hash(code) and is_code
      and accepted_at is null and revoked_at is null and expires_at > now()
    for update;
  if not found or private.is_owner(invitation.circle_id) then
    -- Return null instead of raising: an error would roll back this attempt row,
    -- and the guess limit would never count. The app shows null as "wrong code".
    insert into private.invite_code_attempts(user_id) values (auth.uid());
    return null;
  end if;
  -- The account's chosen role must match the role the survivor picked. This is a
  -- convenience check against joining as the wrong kind of person; the circle role
  -- that controls access always comes from the invitation, never from the account.
  select u.raw_user_meta_data ->> 'steady_role' into account_role from auth.users u where u.id = auth.uid();
  if account_role = 'physician' then account_role := 'clinician'; end if;
  if account_role is distinct from invitation.role then
    raise exception 'This code is for a %. Sign in with a % account.', invitation.role, invitation.role using errcode = '42501';
  end if;
  -- Conflict is deliberately an error: a code never silently changes an existing role.
  insert into public.circle_members(circle_id, user_id, role, display_name, details)
  values (invitation.circle_id, auth.uid(), invitation.role, invitation.recipient_name, invitation.recipient_details);
  update public.circle_invitations set accepted_at = now(), recipient_user_id = auth.uid() where id = invitation.id;
  return invitation.circle_id;
end $$;

commit;
