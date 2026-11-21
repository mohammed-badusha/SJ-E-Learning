-- Battles draw all four rounds from the active quant category, but joining
-- validated every subject in battle_rounds. One shared, early-exit readiness
-- check now guards both queueing and match creation so they cannot drift again.
-- Clients also heartbeat every 4 seconds instead of 2, so the "connected"
-- window grows from 5 to 10 seconds; the 15-second forfeit rule is unchanged.
begin;

create or replace function sj_private.battle_pool_ready() returns boolean
language sql stable security definer set search_path='' as $$
 select coalesce((select count(*)>=4 from (
   select 1 from public.questions q
   join public.categories c on c.id=q.category_id and c.slug='quant' and c.is_active
   where q.status='published'
     and (select count(*) from public.question_options o where o.question_id=q.id)=4
   limit 4) available),false)
$$;
revoke all on function sj_private.battle_pool_ready() from public,anon,authenticated;

create or replace function public.join_matchmaking(
 category_id uuid default null, subtopic_id uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); myrating int;
        opponent public.matchmaking_queue; mine public.matchmaking_queue; mid uuid;
begin
 perform sj_private.rate_limit('join',30);
 perform pg_advisory_xact_lock(hashtext('sj_matchmaking_user_'||uid::text));
 select id into mid from public.matches
 where (player1_id=uid or player2_id=uid)
   and status in ('pending','in_progress') limit 1;
 if mid is not null then return jsonb_build_object('match_id',mid); end if;
 if not sj_private.battle_pool_ready() then raise exception 'NOT_ENOUGH_QUESTIONS'; end if;
 select rating into myrating from public.profiles where id=uid;
 insert into public.matchmaking_queue(user_id,category_id,subtopic_id,rating)
 values(uid,null,null,myrating) on conflict(user_id) do nothing;
 select * into mine from public.matchmaking_queue where user_id=uid for update;
 if not found then
  -- Another request may have matched and removed this queue row while this
  -- call waited on its lock. Return that match rather than a null timestamp.
  select id into mid from public.matches
  where (player1_id=uid or player2_id=uid)
    and status in ('pending','in_progress') limit 1;
  if mid is not null then return jsonb_build_object('match_id',mid); end if;
  insert into public.matchmaking_queue(user_id,category_id,subtopic_id,rating)
  values(uid,null,null,myrating) on conflict(user_id) do nothing;
  select * into mine from public.matchmaking_queue where user_id=uid for update;
 end if;
 select * into opponent from public.matchmaking_queue q
 where q.user_id<>uid and q.category_id is not distinct from mine.category_id
   and (q.subtopic_id is not distinct from mine.subtopic_id
     or least(q.joined_at,mine.joined_at)<now()-interval '8 seconds')
   and q.joined_at>now()-interval '60 seconds'
   and abs(q.rating-myrating)<=100+100*floor(extract(epoch from
     (now()-least(q.joined_at,mine.joined_at)))/5)
 order by abs(q.rating-myrating),q.joined_at for update skip locked limit 1;
 if found then
  mid=sj_private.new_match(uid,opponent.user_id,mine.category_id,
   case when mine.subtopic_id is not distinct from opponent.subtopic_id
     then mine.subtopic_id else null end,'live');
 end if;
 return jsonb_build_object('match_id',mid,'joined_at',mine.joined_at,
  'server_now',clock_timestamp(),
  'search_timeout_seconds',coalesce((select value from public.app_settings
    where key='search_timeout_seconds'),'10'::jsonb));
end $$;

create or replace function sj_private.new_match(p1 uuid,p2 uuid,category uuid,topic uuid,mode text)
returns uuid language plpgsql security definer set search_path='' as $$
declare mid uuid; r record; actor record; qid uuid; snap jsonb; correct_rounds int[];
        target int; style text; quant_id uuid; selected_ids uuid[]='{}'::uuid[];
        ready_at timestamptz;
begin
 for actor in select id from public.profiles where id in(p1,p2) and not is_bot order by id loop
  perform pg_advisory_xact_lock(hashtext('sj_question_player_'||actor.id::text));
 end loop;
 select id into quant_id from public.categories where slug='quant' and is_active;
 if quant_id is null or not sj_private.battle_pool_ready() then
  raise exception 'NOT_ENOUGH_QUESTIONS';
 end if;
 if mode='bot' then
  select b.play_style into style from sj_private.bot_names b
  join public.profiles p on p.full_name=b.name where p.id=p2;
 end if;
 style=coalesce(style,(array['Speedster','Analytical','Balanced','Wildcard'])[1+floor(random()*4)::int]);
 target=2+floor(random()*3)::int;
 select array_agg(i) into correct_rounds
 from (select i from generate_series(0,3) i order by random() limit target) t;
 insert into public.matches(category_id,mode,player1_id,player2_id,started_at,next_tick_at,rules_version,bot_style)
 values(null,mode,p1,p2,now()+interval '3 seconds',now()+interval '3 seconds',2,
        case when mode='bot' then style end) returning id into mid;
 insert into public.match_players(match_id,user_id,rating_before)
 select mid,id,rating from public.profiles where id in(p1,p2);
 for r in select generate_series(0,3) round_index loop
  qid=sj_private.shared_match_question(p1,p2,quant_id,mode,selected_ids);
  selected_ids=array_append(selected_ids,qid);
  snap=sj_private.question_snapshot(qid)||jsonb_build_object('time_limit_seconds',40);
  insert into public.match_questions(match_id,question_index,question_id,snapshot,option_order)
  values(mid,r.round_index,qid,snap,snap->'options');
  if mode='bot' then
   insert into public.bot_plans(match_id,question_index,will_be_correct,response_ms)
   values(mid,r.round_index,r.round_index=any(correct_rounds),
          sj_private.bot_response_ms(style,40,r.round_index=any(correct_rounds)));
  end if;
 end loop;
 if (select count(*) from public.match_questions where match_id=mid)<>4 then
  raise exception 'NOT_ENOUGH_QUESTIONS';
 end if;
 delete from public.matchmaking_queue where user_id in(p1,p2);
 perform realtime.send(jsonb_build_object('match_id',mid),'match_found','user:'||p1::text,true);
 if mode='live' then
  perform realtime.send(jsonb_build_object('match_id',mid),'match_found','user:'||p2::text,true);
 end if;
 ready_at=clock_timestamp();
 update public.matches set started_at=ready_at+interval '3 seconds',
   next_tick_at=ready_at+interval '3 seconds' where id=mid;
 update public.match_players set heartbeat_at=ready_at where match_id=mid;
 return mid;
end $$;


create or replace function public.heartbeat_match(match_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); m public.matches;
        rival uuid; connected boolean; answered_count int;
begin
 select * into m from public.matches
 where id=heartbeat_match.match_id and (player1_id=uid or player2_id=uid);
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

-- The current question carries its subject name in the existing match-state
-- response, so every round label follows the selected question automatically.
create or replace function public.get_match_state(match_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); m public.matches; mq public.match_questions;
begin
 select * into m from public.matches where id=match_id and (player1_id=uid or player2_id=uid);
 if not found then raise exception 'MATCH_NOT_FOUND' using errcode='42501'; end if;
 update public.match_players set heartbeat_at=now() where match_players.match_id=get_match_state.match_id and user_id=uid;
 select * into mq from public.match_questions where match_questions.match_id=get_match_state.match_id and question_index=m.current_question_index;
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

commit;
