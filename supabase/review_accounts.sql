-- Google Play review accounts (one admin, one student) that sign in with email + password.
-- Run ONCE in Supabase -> SQL Editor AFTER migration 202612090045 has been applied.
-- Strong random passwords are generated inside the database and shown in the result grid.
-- Re-running is safe: existing accounts get new passwords. Copy the pairs into Play Console ->
-- App content -> App access. Nothing secret is stored in this file.
create temp table review_pw(account text, email text, password text);
do $$
declare
 admin_password text := 'Sj-'||substr(replace(gen_random_uuid()::text,'-',''),1,16)||'!';
 student_password text := 'Sj-'||substr(replace(gen_random_uuid()::text,'-',''),1,16)||'!';
 admin_role text := 'viewer'; -- 'viewer' (read-only), 'editor' or 'super_admin'
 acct record; uid uuid;
begin
 if to_regclass('sj_private.password_logins') is null then
  raise exception 'Apply migration 202612090045 first';
 end if;
 for acct in select * from (values
  ('playreview.admin@sjacademy.in','Play Review Admin','+919000000001',admin_password,true),
  ('playreview.student@sjacademy.in','Play Review Student','+919000000002',student_password,false)
 ) as t(email,name,phone,pw,is_admin) loop
  select id into uid from auth.users where lower(email)=acct.email;
  if uid is null then
   uid := gen_random_uuid();
   insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
     raw_app_meta_data,raw_user_meta_data,created_at,updated_at,
     confirmation_token,recovery_token,email_change,email_change_token_new)
   values('00000000-0000-0000-0000-000000000000',uid,'authenticated','authenticated',acct.email,
     crypt(acct.pw,gen_salt('bf')),now(),
     '{"provider":"email","providers":["email"]}',jsonb_build_object('full_name',acct.name),now(),now(),'','','','');
   insert into auth.identities(id,user_id,provider_id,provider,identity_data,last_sign_in_at,created_at,updated_at)
   values(gen_random_uuid(),uid,uid::text,'email',
     jsonb_build_object('sub',uid::text,'email',acct.email,'email_verified',true),now(),now(),now());
  else
   update auth.users set encrypted_password=crypt(acct.pw,gen_salt('bf')),
     email_confirmed_at=coalesce(email_confirmed_at,now()),updated_at=now() where id=uid;
  end if;
  update public.profiles set full_name=acct.name,phone=acct.phone,profile_completed=true,is_banned=false where id=uid;
  insert into sj_private.password_logins(email) values(acct.email) on conflict do nothing;
  insert into review_pw values(case when acct.is_admin then 'Admin (read-only)' else 'Student' end,acct.email,acct.pw);
  if acct.is_admin then
   insert into public.admin_users(email,role,is_active) values(acct.email,admin_role,true)
   on conflict(email) do update set role=excluded.role,is_active=true;
  end if;
 end loop;
end $$;
select * from review_pw order by account;
