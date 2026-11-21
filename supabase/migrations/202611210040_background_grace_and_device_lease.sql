-- Backgrounding grace and a single active device per match.
--
-- 1. A phone that is backgrounded or briefly offline now has 40 seconds (was
--    15) before the match is forfeited. The "connected" indicator still turns
--    off after 10 seconds so the opponent sees the player is away.
-- 2. One device owns each player's seat. A second device can only take over
--    once the owner has missed its heartbeats for the 10-second connected
--    window, so a stale or duplicate client cannot join a live match.
begin;

create or replace function sj_private.forfeit_grace() returns interval
language sql immutable as $$ select interval '40 seconds' $$;

alter table public.match_players add column if not exists device_id text;

create or replace function sj_private.claim_match_device(mid uuid, uid uuid, device text)
returns void language plpgsql security definer set search_path='' as $$
declare cur_device text; seen timestamptz;
begin
 -- Older app versions send no device id and keep the previous behaviour.
 if device is null or length(device)>64 then return; end if;
 select mp.device_id,mp.heartbeat_at into cur_device,seen
 from public.match_players mp where mp.match_id=mid and mp.user_id=uid for update;
 if not found then return; end if;
 if cur_device is null or cur_device=device or seen<clock_timestamp()-interval '10 seconds' then
  if cur_device is distinct from device then
   update public.match_players set device_id=device
   where match_id=mid and user_id=uid;
  end if;
 else
  raise exception 'DEVICE_CONFLICT' using errcode='42501';
 end if;
end $$;
revoke all on function sj_private.claim_match_device(uuid,uuid,text) from public,anon,authenticated;

create or replace function sj_private.tick_match(mid uuid) returns void
language plpgsql security definer set search_path='' as $$
declare m public.matches; mq public.match_questions; bp public.bot_plans;
        n int; oid uuid; q jsonb; d1 boolean; d2 boolean;
        bot_at timestamptz; wake_at timestamptz;
begin
 select * into m from public.matches where id=mid for update skip locked;
 if not found or m.status not in ('pending','in_progress') then return; end if;
 select heartbeat_at<now()-sj_private.forfeit_grace() into d1
 from public.match_players where match_id=mid and user_id=m.player1_id;
 select heartbeat_at<now()-sj_private.forfeit_grace() into d2
 from public.match_players where match_id=mid and user_id=m.player2_id;
 if m.mode='bot' then d2=false; end if;
 if d1 or d2 then
  perform sj_private.finalize_match(mid,
    case when d1 then m.player2_id else m.player1_id end,d1 and d2);
  return;
 end if;
 select * into mq from public.match_questions
 where match_id=mid and question_index=m.current_question_index for update;
 if m.phase in ('countdown','result') and now()>=m.next_tick_at then
  if m.phase='result' then
   if not exists(select 1 from public.match_questions
     where match_id=mid and question_index=m.current_question_index+1) then
    perform sj_private.finalize_match(mid); return;
   end if;
   update public.matches set current_question_index=current_question_index+1
   where id=mid returning * into m;
   select * into mq from public.match_questions
   where match_id=mid and question_index=m.current_question_index;
  end if;
  update public.match_questions
  set started_at=clock_timestamp(),
      deadline_at=clock_timestamp()+make_interval(secs=>(snapshot->>'time_limit_seconds')::int)
  where id=mq.id returning * into mq;
  wake_at=mq.deadline_at+interval '500 milliseconds';
  if m.mode='bot' then
   select * into bp from public.bot_plans
   where match_id=mid and question_index=m.current_question_index;
   if bp.response_ms<(mq.snapshot->>'time_limit_seconds')::int*1000 then
    bot_at=mq.started_at+make_interval(secs=>bp.response_ms::numeric/1000);
    wake_at=least(wake_at,bot_at);
   end if;
  end if;
  update public.matches set status='in_progress',phase='question',next_tick_at=wake_at
  where id=mid;
  perform sj_private.emit(mid,'question_start',
   sj_private.safe_question(mq.snapshot)||jsonb_build_object(
    'started_at',mq.started_at,'deadline_at',mq.deadline_at,
    'question_index',mq.question_index));
  return;
 end if;
 if m.phase<>'question' then return; end if;
 q=mq.snapshot;
 if m.mode='bot' then
  select * into bp from public.bot_plans
  where match_id=mid and question_index=m.current_question_index;
  if bp.response_ms<(q->>'time_limit_seconds')::int*1000
     and clock_timestamp()>=mq.started_at+make_interval(secs=>bp.response_ms::numeric/1000)
     and clock_timestamp()<mq.deadline_at then
   select (value->>'id')::uuid into oid from jsonb_array_elements(q->'options')
   where ((value->>'id'=q->>'correct_option_id')=bp.will_be_correct)
   order by random() limit 1;
   insert into public.match_answers(match_id,question_index,user_id,option_id,
     is_correct,response_ms,points)
   values(mid,m.current_question_index,m.player2_id,oid,bp.will_be_correct,
     bp.response_ms,case when m.rules_version=2 then
       sj_private.battle_score(bp.will_be_correct,bp.response_ms,
         (q->>'time_limit_seconds')::int)
      else sj_private.score(bp.will_be_correct,bp.response_ms,
         (q->>'time_limit_seconds')::int,
         m.current_question_index=(select max(question_index)
           from public.match_questions where match_id=mid)) end)
   on conflict(match_id,question_index,user_id) do nothing;
  end if;
 end if;
 select count(*) into n from public.match_answers
 where match_id=mid and question_index=m.current_question_index;
 if n=2 or now()>mq.deadline_at+interval '500 milliseconds' then
  update public.match_questions set revealed_at=now() where id=mq.id;
  update public.matches set phase='result',next_tick_at=now()+interval '2 seconds'
  where id=mid;
  perform sj_private.emit(mid,'question_result',
    jsonb_build_object('question_index',mq.question_index));
 else
  -- submit_answer also invokes tick_match before the bot's scheduled time.
  -- Keep that wake-up until the bot answers; then wait for the deadline.
  wake_at=mq.deadline_at+interval '500 milliseconds';
  if m.mode='bot' and bp.response_ms<(q->>'time_limit_seconds')::int*1000
     and not exists(select 1 from public.match_answers a
       where a.match_id=mid and a.question_index=m.current_question_index
         and a.user_id=m.player2_id) then
   wake_at=least(wake_at,
     mq.started_at+make_interval(secs=>bp.response_ms::numeric/1000));
  end if;
  update public.matches set next_tick_at=wake_at
  where id=mid and next_tick_at is distinct from wake_at;
 end if;
end $$;

create or replace function sj_private.tick_all() returns void
language plpgsql security definer set search_path='' as $$
declare due record; tick_started_at timestamptz=clock_timestamp();
begin
 -- Cron may launch another tick while the previous one is still running.
 -- A skipped run is safe: due work remains due for the next second.
 if not pg_try_advisory_xact_lock(hashtext('sj_match_engine_tick')) then return; end if;
 for due in
  select id from (
   select id,next_tick_at as wake_at from public.matches
   where status in ('pending','in_progress') and next_tick_at<=tick_started_at
   union all
   select m.id,
     least(p1.heartbeat_at,
       case when m.mode='live' then p2.heartbeat_at else p1.heartbeat_at end)
       +sj_private.forfeit_grace() as wake_at
   from public.matches m
   join public.match_players p1 on p1.match_id=m.id
     and p1.user_id=m.player1_id
   join public.match_players p2 on p2.match_id=m.id
     and p2.user_id=m.player2_id
   where m.status in ('pending','in_progress')
     and (p1.heartbeat_at<tick_started_at-sj_private.forfeit_grace()
       or (m.mode='live' and
         p2.heartbeat_at<tick_started_at-sj_private.forfeit_grace()))
  ) pending group by id order by min(wake_at)
 loop
  begin
   perform sj_private.tick_match(due.id);
  exception when deadlock_detected or serialization_failure then
   -- The failed match subtransaction rolls back; its due timestamp remains
   -- eligible for the next cron pass instead of losing the event.
   null;
  when others then
   -- A transient broadcast/database failure also leaves the match due.
   -- Continue other matches and let the next second retry this one.
   raise warning 'MATCH_TICK_RETRY match=% state=%',due.id,sqlstate;
  end;
 end loop;
 delete from public.matchmaking_queue where joined_at<now()-interval '60 seconds';
end $$;

-- Public RPCs gain an optional device id. The reviewed bodies are carried over
-- unchanged into private cores; the public wrappers only claim the device seat.
create or replace function sj_private.get_match_state_core(match_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); m public.matches; mq public.match_questions;
begin
 select * into m from public.matches where id=match_id and (player1_id=uid or player2_id=uid);
 if not found then raise exception 'MATCH_NOT_FOUND' using errcode='42501'; end if;
 update public.match_players set heartbeat_at=now() where match_players.match_id=get_match_state_core.match_id and user_id=uid;
 select * into mq from public.match_questions where match_questions.match_id=get_match_state_core.match_id and question_index=m.current_question_index;
 return jsonb_build_object('match_id',m.id,'status',m.status,'rules_version',m.rules_version,'phase',m.phase,'mode',m.mode,'question_index',m.current_question_index,
 'question_count',(select count(*) from public.match_questions q where q.match_id=m.id),'server_now',clock_timestamp(),'starts_at',m.started_at,
 'label_bots',coalesce((select value from public.app_settings where key='label_bots'),'true'::jsonb),
 'players',(select jsonb_agg(jsonb_build_object('id',p.id,'full_name',p.full_name,'level',p.level,'avatar_url',p.avatar_url,'rating',mp.rating_before,'score',coalesce((select sum(points) from public.match_answers a join public.match_questions q on q.match_id=a.match_id and q.question_index=a.question_index where a.match_id=m.id and a.user_id=p.id and q.revealed_at is not null),0),
 'rating_after',mp.rating_after,'xp_gained',mp.xp_gained,'result',mp.result,'connected',p.is_bot or mp.heartbeat_at>now()-interval '10 seconds')) from public.match_players mp join public.profiles p on p.id=mp.user_id where mp.match_id=m.id),
 'question',case when mq.started_at is null then null else sj_private.safe_question(mq.snapshot)||jsonb_build_object(
   'started_at',mq.started_at,'deadline_at',mq.deadline_at,
   'subject_name',(select c.name from public.categories c where c.id=(mq.snapshot->>'category_id')::uuid)) end,
 'answered',(select coalesce(jsonb_agg(a.user_id),'[]') from public.match_answers a where a.match_id=m.id and a.question_index=m.current_question_index),
 'result',case when mq.revealed_at is not null then jsonb_build_object('correct_option_id',mq.snapshot->>'correct_option_id','explanation',mq.snapshot->>'explanation',
 'answers',(select coalesce(jsonb_agg(jsonb_build_object('user_id',a.user_id,'option_id',a.option_id,'points',a.points)),'[]') from public.match_answers a where a.match_id=m.id and a.question_index=m.current_question_index)) else null end);
end $$;

create or replace function sj_private.submit_answer_core(match_id uuid, question_index int, option_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); m public.matches; mq public.match_questions; elapsed int; correct boolean; points numeric;
begin
 perform sj_private.rate_limit('answer',120);
 select * into m from public.matches where id=match_id and (player1_id=uid or player2_id=uid) for update;
 if not found then raise exception 'MATCH_NOT_FOUND' using errcode='42501'; end if;
 if exists(select 1 from public.match_answers a where a.match_id=submit_answer_core.match_id and a.question_index=submit_answer_core.question_index and a.user_id=uid) then return jsonb_build_object('accepted',true); end if;
 select * into mq from public.match_questions where match_questions.match_id=submit_answer_core.match_id and match_questions.question_index=submit_answer_core.question_index;
 if m.status<>'in_progress' or m.phase<>'question' or m.current_question_index<>question_index or clock_timestamp()>mq.deadline_at+interval '500 milliseconds' then raise exception 'TIME_UP'; end if;
 if not exists(select 1 from jsonb_array_elements(mq.snapshot->'options') where value->>'id'=option_id::text) then raise exception 'INVALID_OPTION'; end if;
 elapsed=greatest(0,floor(extract(epoch from(clock_timestamp()-mq.started_at))*1000)::int);
 correct=option_id::text=mq.snapshot->>'correct_option_id';
 points=case when m.rules_version=2 then sj_private.battle_score(correct,elapsed,(mq.snapshot->>'time_limit_seconds')::int) else sj_private.score(correct,elapsed,(mq.snapshot->>'time_limit_seconds')::int,question_index=(select max(q.question_index) from public.match_questions q where q.match_id=submit_answer_core.match_id)) end;
 insert into public.match_answers(match_id,question_index,user_id,option_id,is_correct,response_ms,points) values(match_id,question_index,uid,option_id,correct,elapsed,points);
 perform sj_private.emit(match_id,'opponent_answered',jsonb_build_object('user_id',uid,'question_index',question_index));
 perform sj_private.tick_match(match_id);
 return jsonb_build_object('accepted',true);
end $$;

create or replace function sj_private.heartbeat_match_core(match_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); m public.matches;
        rival uuid; connected boolean; answered_count int;
begin
 select * into m from public.matches
 where id=heartbeat_match_core.match_id and (player1_id=uid or player2_id=uid);
 if not found then raise exception 'MATCH_NOT_FOUND' using errcode='42501'; end if;
 if m.status in ('pending','in_progress') then
  update public.match_players set heartbeat_at=clock_timestamp()
  where match_players.match_id=m.id and user_id=uid;
 end if;
 rival=case when m.player1_id=uid then m.player2_id else m.player1_id end;
 select (m.mode='bot' and rival=m.player2_id)
   or mp.heartbeat_at>clock_timestamp()-interval '10 seconds'
 into connected from public.match_players mp
 where mp.match_id=m.id and mp.user_id=rival;
 select count(*) into answered_count from public.match_answers a
 where a.match_id=m.id and a.question_index=m.current_question_index;
 return jsonb_build_object('status',m.status,'phase',m.phase,
  'question_index',m.current_question_index,'answered_count',answered_count,
  'opponent_connected',connected,'server_now',clock_timestamp());
end $$;

drop function public.get_match_state(uuid);
drop function public.submit_answer(uuid,int,uuid);
drop function public.heartbeat_match(uuid);
revoke all on function sj_private.get_match_state_core(uuid),
  sj_private.submit_answer_core(uuid,int,uuid),
  sj_private.heartbeat_match_core(uuid) from public,anon,authenticated;

create function public.get_match_state(match_id uuid, device_id text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform sj_private.claim_match_device(match_id,sj_private.require_player(),device_id);
 return sj_private.get_match_state_core(match_id);
end $$;

create function public.submit_answer(match_id uuid, question_index int, option_id uuid,
  device_id text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform sj_private.claim_match_device(match_id,sj_private.require_player(),device_id);
 return sj_private.submit_answer_core(match_id,question_index,option_id);
end $$;

create function public.heartbeat_match(match_id uuid, device_id text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform sj_private.claim_match_device(match_id,sj_private.require_player(),device_id);
 return sj_private.heartbeat_match_core(match_id);
end $$;

revoke all on function public.get_match_state(uuid,text),
  public.submit_answer(uuid,int,uuid,text),
  public.heartbeat_match(uuid,text) from public,anon;
grant execute on function public.get_match_state(uuid,text),
  public.submit_answer(uuid,int,uuid,text),
  public.heartbeat_match(uuid,text) to authenticated;

commit;
