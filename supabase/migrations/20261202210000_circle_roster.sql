-- Lets every member of a circle see who else is in it.
-- Returns only role, display name, details and whether the row is the caller.
-- No user ids or emails are exposed. circle_members stays owner-readable.
create function public.circle_roster(c uuid)
returns table(role text, display_name text, details text, is_you boolean)
language sql stable security definer set search_path = '' as $$
  select 'survivor'::text, null::text, null::text, ci.owner_id = auth.uid()
  from public.circles ci where ci.id = c and private.is_member(c)
  union all
  select m.role, m.display_name, m.details, m.user_id = auth.uid()
  from public.circle_members m where m.circle_id = c and private.is_member(c)
$$;
revoke all on function public.circle_roster(uuid) from public, anon;
grant execute on function public.circle_roster(uuid) to authenticated;
