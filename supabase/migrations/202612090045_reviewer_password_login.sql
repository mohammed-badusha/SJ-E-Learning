-- Allow a short allowlist of email/password accounts (Google Play reviewers) to hold
-- an admin role. Everyone else still needs a verified Google identity. Public sign-up
-- stays disabled; allowlisted accounts are created by the project owner only.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';
create table sj_private.password_logins (
 email text primary key check(email=lower(trim(email)))
);
alter table sj_private.password_logins enable row level security;
revoke all on sj_private.password_logins from public,anon,authenticated,service_role;

create or replace function public.get_my_role() returns text language plpgsql security definer set search_path='' as $$
declare result text;
begin
 -- Trust the verified server-side identity, never user-editable metadata or a submitted email.
 select a.role into result from public.admin_users a join auth.users u on lower(u.email)=a.email
 where u.id=auth.uid() and u.email_confirmed_at is not null
 and (u.raw_app_meta_data->>'provider'='google' or exists(select 1 from sj_private.password_logins l where l.email=lower(u.email)))
 and a.is_active and not exists(select 1 from public.profiles p where p.id=u.id and p.is_banned);
 if result is not null then update public.admin_users set user_id=auth.uid() where email=(select lower(email) from auth.users where id=auth.uid()); end if;
 return coalesce(result,'student');
end $$;

create or replace function public.is_admin(min_role text default 'viewer') returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.admin_users a join auth.users u on lower(u.email)=a.email
 join public.profiles p on p.id=u.id
 where u.id=auth.uid() and u.email_confirmed_at is not null
 and (u.raw_app_meta_data->>'provider'='google' or exists(select 1 from sj_private.password_logins l where l.email=lower(u.email)))
 and a.is_active and not p.is_banned and p.profile_completed and
 case min_role when 'super_admin' then a.role='super_admin' when 'editor' then a.role in ('editor','super_admin') when 'viewer' then true else false end)
$$;
commit;
