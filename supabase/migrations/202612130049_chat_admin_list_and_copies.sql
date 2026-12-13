-- 1. Admins can see who is muted or banned from chat, so it can be lifted even
--    after that person's messages and reports have expired.
-- 2. Live delivery keeps its own copy of each broadcast for about three days.
--    Remove chat copies on delete, account deletion and after one day.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';

create function public.admin_chat_restricted() returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 perform sj_private.require_admin();
 return (select coalesce(jsonb_agg(jsonb_build_object('user_id',c.user_id,'name',p.full_name,
   'muted_until',case when c.muted_until<>'infinity' then c.muted_until end) order by p.full_name,c.user_id),'[]')
  from sj_private.chat_members c join public.profiles p on p.id=c.user_id
  where c.muted_until>now());
end $$;
revoke all on function public.admin_chat_restricted() from public,anon,authenticated;
grant execute on function public.admin_chat_restricted() to authenticated;

create or replace function public.admin_delete_chat_message(message uuid) returns void
language plpgsql security definer set search_path='' as $$
declare author uuid;
begin
 perform sj_private.require_admin('editor');
 delete from sj_private.chat_messages where id=message returning user_id into author;
 update sj_private.chat_reports set resolved_at=now() where message_ref=message and resolved_at is null;
 if author is null then return; end if;
 -- The audit trail records who, not what: message text is not kept past a day.
 perform sj_private.audit('delete','chat_messages',message::text,jsonb_build_object('user_id',author));
 delete from realtime.messages where topic='chat:global' and payload->>'id'=message::text;
 perform realtime.send(jsonb_build_object('id',message),'deleted','chat:global',true);
end $$;

create or replace function sj_private.purge_chat() returns void
language plpgsql security definer set search_path='' as $$
begin
 delete from sj_private.chat_messages where created_at<=now()-interval '1 day';
 delete from sj_private.chat_reports where created_at<=now()-interval '7 days' or resolved_at<=now()-interval '1 day';
 -- inserted_at is stored as UTC without a time zone.
 delete from realtime.messages where topic='chat:global'
  and inserted_at<=(now() at time zone 'utc')-interval '1 day';
end $$;

create or replace function sj_private.forget_chat_member() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 delete from sj_private.chat_messages where user_id=new.id;
 delete from sj_private.chat_reports where reporter_id=new.id or reported_id=new.id;
 delete from sj_private.chat_blocks where blocker_id=new.id or blocked_id=new.id;
 delete from sj_private.chat_members where user_id=new.id;
 delete from realtime.messages where topic='chat:global' and payload->>'user_id'=new.id::text;
 return new;
end $$;

commit;
