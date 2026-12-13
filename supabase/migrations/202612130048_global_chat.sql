-- Global chat: one room for every signed-in student.
-- Tables are private; clients only use the guarded functions below.
-- Messages live for one day. A reported message keeps a copy for admins until
-- it is handled, for at most seven days.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';

create table sj_private.chat_messages (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references public.profiles(id) on delete cascade,
 body text not null check(char_length(body) between 1 and 300),
 created_at timestamptz not null default clock_timestamp()
);
create index chat_messages_recent on sj_private.chat_messages(created_at desc,id desc);
create index chat_messages_author on sj_private.chat_messages(user_id);

-- muted_until='infinity' is a chat ban. It does not touch the rest of the app.
create table sj_private.chat_members (
 user_id uuid primary key references public.profiles(id) on delete cascade,
 rules_accepted_at timestamptz,
 muted_until timestamptz
);

create table sj_private.chat_reports (
 message_ref uuid not null,
 reporter_id uuid not null references public.profiles(id) on delete cascade,
 reported_id uuid not null references public.profiles(id) on delete cascade,
 body text not null,
 created_at timestamptz not null default now(),
 resolved_at timestamptz,
 primary key(message_ref,reporter_id)
);
create index chat_reports_open on sj_private.chat_reports(created_at) where resolved_at is null;

create table sj_private.chat_blocks (
 blocker_id uuid not null references public.profiles(id) on delete cascade,
 blocked_id uuid not null references public.profiles(id) on delete cascade,
 created_at timestamptz not null default now(),
 primary key(blocker_id,blocked_id),
 check(blocker_id<>blocked_id)
);

alter table sj_private.chat_messages enable row level security;
alter table sj_private.chat_members enable row level security;
alter table sj_private.chat_reports enable row level security;
alter table sj_private.chat_blocks enable row level security;
revoke all on sj_private.chat_messages,sj_private.chat_members,sj_private.chat_reports,sj_private.chat_blocks
 from public,anon,authenticated;

create function sj_private.chat_message_json(m sj_private.chat_messages) returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('id',m.id,'user_id',m.user_id,'name',p.full_name,'avatar_url',p.avatar_url,
  'body',m.body,'created_at',m.created_at)
 from public.profiles p where p.id=m.user_id
$$;

-- Newest 100 messages, oldest first. Pass the oldest one back to read further.
create function public.get_chat(before_at timestamptz default null, before_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); me sj_private.chat_members;
begin
 select * into me from sj_private.chat_members where user_id=uid;
 return jsonb_build_object(
  'rules_accepted',me.rules_accepted_at is not null,
  'banned',coalesce(me.muted_until='infinity',false),
  'muted_until',case when me.muted_until>now() and me.muted_until<>'infinity' then me.muted_until end,
  'can_moderate',public.is_admin('editor'),
  'blocked',(select coalesce(jsonb_agg(jsonb_build_object('user_id',b.blocked_id,'name',p.full_name) order by b.created_at),'[]')
    from sj_private.chat_blocks b join public.profiles p on p.id=b.blocked_id where b.blocker_id=uid),
  'messages',(select coalesce(jsonb_agg(sj_private.chat_message_json(r::sj_private.chat_messages) order by r.created_at,r.id),'[]') from (
    select m.* from sj_private.chat_messages m join public.profiles p on p.id=m.user_id
    where m.created_at>now()-interval '1 day' and not p.is_banned and p.deleted_at is null
     and (before_at is null or (m.created_at,m.id)<(before_at,before_id))
     and not exists(select 1 from sj_private.chat_blocks b where b.blocker_id=uid and b.blocked_id=m.user_id)
     and not exists(select 1 from sj_private.chat_reports x where x.reporter_id=uid and x.message_ref=m.id)
    order by m.created_at desc,m.id desc limit 100) r));
end $$;

create function public.accept_chat_rules() returns void language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player();
begin
 insert into sj_private.chat_members(user_id,rules_accepted_at) values(uid,now())
 on conflict(user_id) do update set rules_accepted_at=coalesce(sj_private.chat_members.rules_accepted_at,now());
end $$;

-- client_id makes a retried send harmless and lets the sender recognise its echo.
create function public.send_chat_message(message text, client_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); me sj_private.chat_members; row sj_private.chat_messages; content text;
begin
 select * into me from sj_private.chat_members where user_id=uid;
 if me.rules_accepted_at is null then raise exception 'CHAT_RULES_REQUIRED' using errcode='42501'; end if;
 if me.muted_until>now() then raise exception 'CHAT_MUTED' using errcode='42501'; end if;
 content=regexp_replace(regexp_replace(coalesce(message,''),E'\r','','g'),E'^\\s+|\\s+$','','g');
 content=regexp_replace(content,E'\n{3,}',E'\n\n','g');
 if client_id is null or char_length(content) not between 1 and 300 then raise exception 'CHAT_INVALID'; end if;
 if content ~* '(https?://|www\.|[a-z0-9-]\.(com|in|net|org|me|io|co|ly|app|xyz|info|link)\y)' then
  raise exception 'CHAT_NO_LINKS'; end if;
 if content ~ '(^|[^0-9])(\+?91[ -]?)?[6-9]([ .-]?[0-9]){9}($|[^0-9])' then raise exception 'CHAT_NO_PHONES'; end if;
 insert into sj_private.chat_messages(id,user_id,body) values(client_id,uid,content)
 on conflict(id) do nothing returning * into row;
 if row.id is null then
  select * into row from sj_private.chat_messages where id=client_id and user_id=uid;
  if row.id is null then raise exception 'CHAT_INVALID'; end if;
  return sj_private.chat_message_json(row);
 end if;
 perform realtime.send(sj_private.chat_message_json(row),'message','chat:global',true);
 return sj_private.chat_message_json(row);
end $$;

create function public.report_chat_message(message uuid) returns void
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); row sj_private.chat_messages;
begin
 select * into row from sj_private.chat_messages where id=message;
 if row.id is null then raise exception 'CHAT_MESSAGE_GONE'; end if;
 if row.user_id=uid then raise exception 'CHAT_INVALID'; end if;
 insert into sj_private.chat_reports(message_ref,reporter_id,reported_id,body) values(row.id,uid,row.user_id,row.body)
 on conflict do nothing;
end $$;

create function public.block_chat_user(target uuid) returns void
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player();
begin
 if target=uid or not exists(select 1 from public.profiles where id=target) then raise exception 'CHAT_INVALID'; end if;
 insert into sj_private.chat_blocks(blocker_id,blocked_id) values(uid,target) on conflict do nothing;
end $$;

create function public.unblock_chat_user(target uuid) returns void
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player();
begin
 delete from sj_private.chat_blocks where blocker_id=uid and blocked_id=target;
end $$;

create function public.admin_chat_reports() returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 perform sj_private.require_admin();
 return (select coalesce(jsonb_agg(r order by r.first_reported),'[]') from (
  select x.message_ref message_id, x.reported_id user_id, p.full_name name, min(x.body) body,
   count(*)::int reports, min(x.created_at) first_reported,
   exists(select 1 from sj_private.chat_messages m where m.id=x.message_ref) still_visible,
   coalesce(bool_or(c.muted_until>now()),false) restricted
  from sj_private.chat_reports x join public.profiles p on p.id=x.reported_id
  left join sj_private.chat_members c on c.user_id=x.reported_id
  where x.resolved_at is null and x.created_at>now()-interval '7 days'
  group by x.message_ref,x.reported_id,p.full_name order by min(x.created_at) limit 100) r);
end $$;

create function public.admin_delete_chat_message(message uuid) returns void
language plpgsql security definer set search_path='' as $$
declare author uuid;
begin
 perform sj_private.require_admin('editor');
 delete from sj_private.chat_messages where id=message returning user_id into author;
 update sj_private.chat_reports set resolved_at=now() where message_ref=message and resolved_at is null;
 if author is null then return; end if;
 -- The audit trail records who, not what: message text is not kept past a day.
 perform sj_private.audit('delete','chat_messages',message::text,jsonb_build_object('user_id',author));
 perform realtime.send(jsonb_build_object('id',message),'deleted','chat:global',true);
end $$;

-- hours: null bans from chat, 0 lifts any restriction, otherwise mutes that long.
create function public.admin_restrict_chat_user(target uuid, hours int default null) returns void
language plpgsql security definer set search_path='' as $$
declare until_at timestamptz;
begin
 perform sj_private.require_admin('editor');
 if not exists(select 1 from public.profiles where id=target and not is_bot) or target=auth.uid()
  or hours<0 or hours>720 then raise exception 'CHAT_INVALID'; end if;
 until_at=case when hours is null then 'infinity'::timestamptz when hours=0 then null
  else now()+make_interval(hours=>hours) end;
 insert into sj_private.chat_members(user_id,muted_until) values(target,until_at)
 on conflict(user_id) do update set muted_until=excluded.muted_until;
 perform sj_private.audit(case when hours is null then 'chat_ban' when hours=0 then 'chat_unmute' else 'chat_mute' end,
  'profiles',target::text,jsonb_build_object('hours',hours));
end $$;

create function public.admin_resolve_chat_report(message uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 perform sj_private.require_admin('editor');
 update sj_private.chat_reports set resolved_at=now() where message_ref=message and resolved_at is null;
 if found then perform sj_private.audit('dismiss_report','chat_messages',message::text,'{}'); end if;
end $$;

create function sj_private.purge_chat() returns void language plpgsql security definer set search_path='' as $$
begin
 delete from sj_private.chat_messages where created_at<=now()-interval '1 day';
 delete from sj_private.chat_reports where created_at<=now()-interval '7 days' or resolved_at<=now()-interval '1 day';
end $$;

-- Account deletion anonymises the profile row, so clear chat data explicitly.
create function sj_private.forget_chat_member() returns trigger language plpgsql security definer set search_path='' as $$
begin
 delete from sj_private.chat_messages where user_id=new.id;
 delete from sj_private.chat_reports where reporter_id=new.id or reported_id=new.id;
 delete from sj_private.chat_blocks where blocker_id=new.id or blocked_id=new.id;
 delete from sj_private.chat_members where user_id=new.id;
 return new;
end $$;
create trigger forget_chat after update of deleted_at on public.profiles
 for each row when (new.deleted_at is not null) execute function sj_private.forget_chat_member();

create function public.can_read_chat() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.profiles where id=auth.uid() and profile_completed and not is_banned and not is_bot)
$$;
-- No insert policy: clients cannot broadcast a message that skipped the checks.
create policy chat_receive on realtime.messages for select to authenticated using(
 realtime.topic()='chat:global' and public.can_read_chat()
);

revoke all on function sj_private.chat_message_json(sj_private.chat_messages),sj_private.purge_chat(),
 sj_private.forget_chat_member() from public,anon,authenticated;
revoke all on function public.get_chat(timestamptz,uuid),public.accept_chat_rules(),
 public.send_chat_message(text,uuid),public.report_chat_message(uuid),public.block_chat_user(uuid),
 public.unblock_chat_user(uuid),public.admin_chat_reports(),public.admin_delete_chat_message(uuid),
 public.admin_restrict_chat_user(uuid,int),public.admin_resolve_chat_report(uuid),public.can_read_chat()
 from public,anon,authenticated;
grant execute on function public.get_chat(timestamptz,uuid),public.accept_chat_rules(),
 public.send_chat_message(text,uuid),public.report_chat_message(uuid),public.block_chat_user(uuid),
 public.unblock_chat_user(uuid),public.admin_chat_reports(),public.admin_delete_chat_message(uuid),
 public.admin_restrict_chat_user(uuid,int),public.admin_resolve_chat_report(uuid),public.can_read_chat()
 to authenticated;

-- Hourly, never in the every-second match job. Absent in the local test database.
do $$ begin
 if exists(select 1 from pg_extension where extname='pg_cron') then
  perform cron.schedule('sj-chat-purge','7 * * * *','select sj_private.purge_chat()');
 end if;
end $$;

commit;
