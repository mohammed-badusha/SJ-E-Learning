-- Five official human/bot 1v1 starts per human player per IST day.
-- Existing matches and gameplay data are never rewritten.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';
-- Serialize the initial ledger snapshot with live starts. Reads remain allowed.
-- The countdown trigger below also covers an OLD function invocation that was
-- already running and resumes its INSERT after this transaction commits.
lock table public.matches in share row exclusive mode;
create table sj_private.daily_match_chances (
 match_id uuid not null,
 user_id uuid not null references public.profiles(id) on delete cascade,
 match_day date not null,
 charged_at timestamptz not null,
 primary key(match_id,user_id)
);
create index daily_match_chances_player_day on sj_private.daily_match_chances(user_id,match_day);
alter table sj_private.daily_match_chances enable row level security;
revoke all on sj_private.daily_match_chances from public,anon,authenticated,service_role;
create table sj_private.daily_match_counts (
 user_id uuid not null references public.profiles(id) on delete cascade,
 match_day date not null,
 used smallint not null check(used between 0 and 5),
 primary key(user_id,match_day)
);
alter table sj_private.daily_match_counts enable row level security;
revoke all on sj_private.daily_match_counts from public,anon,authenticated,service_role;

create function sj_private.match_day(at_time timestamptz) returns date
language sql immutable set search_path='' as $$ select (at_time at time zone 'Asia/Kolkata')::date $$;

create function sj_private.remaining_match_chances(player uuid,at_time timestamptz default clock_timestamp()) returns int
language sql stable security definer set search_path='' as $$
 select 5-coalesce((select used from sj_private.daily_match_counts
 where user_id=player and match_day=sj_private.match_day(at_time)),0)
$$;

create function sj_private.require_match_chance(player uuid) returns void
language plpgsql security definer set search_path='' as $$ begin
 if sj_private.remaining_match_chances(player)=0 then raise exception 'DAILY_MATCH_LIMIT_REACHED'; end if;
end $$;

create function sj_private.consume_match_chances(mid uuid) returns void
language plpgsql security definer set search_path='' as $$
declare actor record; charged timestamptz; day date; new_used int;
begin
 -- One ordered lock per human makes check+charge atomic across devices/requests.
 for actor in select p.id from public.profiles p join public.matches m
   on p.id in(m.player1_id,m.player2_id) where m.id=mid and not p.is_bot order by p.id loop
  perform pg_advisory_xact_lock(hashtext('sj_daily_1v1_'||actor.id::text));
 end loop;
 -- Sample after waiting for locks: a transaction waiting across midnight uses
 -- the new IST day, rather than the transaction's stale now() timestamp.
 charged=clock_timestamp(); day=sj_private.match_day(charged);
 for actor in select p.id from public.profiles p join public.matches m
   on p.id in(m.player1_id,m.player2_id) where m.id=mid and not p.is_bot order by p.id loop
  if exists(select 1 from sj_private.daily_match_chances where match_id=mid and user_id=actor.id) then continue; end if;
  insert into sj_private.daily_match_chances values(mid,actor.id,day,charged);
  insert into sj_private.daily_match_counts(user_id,match_day,used) values(actor.id,day,1)
  on conflict(user_id,match_day) do update set used=sj_private.daily_match_counts.used+1
  where sj_private.daily_match_counts.used<5 returning used into new_used;
  if not found then raise exception 'DAILY_MATCH_LIMIT_REACHED'; end if;
  perform realtime.send(jsonb_build_object('table','daily_match_chances'),'changed','data:user:'||actor.id::text,true);
 end loop;
end $$;

create function sj_private.charge_match_countdown() returns trigger
language plpgsql security definer set search_path='' as $$ begin
 perform sj_private.consume_match_chances(new.id);
 return null;
end $$;
revoke all on function sj_private.charge_match_countdown() from public,anon,authenticated,service_role;
create trigger charge_daily_match_countdown after update of started_at on public.matches
for each row when(old.status='pending' and new.status='pending')
execute function sj_private.charge_match_countdown();

create function public.get_daily_match_chances() returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); instant timestamptz=clock_timestamp(); day date; used int;
begin
 day=sj_private.match_day(instant);
 used=5-sj_private.remaining_match_chances(uid,instant);
 return jsonb_build_object('limit',5,'used',used,'remaining',greatest(0,5-used),'day',day,
  'server_now',instant,'resets_at',(day+1)::timestamp at time zone 'Asia/Kolkata');
end $$;
revoke all on function sj_private.match_day(timestamptz),sj_private.remaining_match_chances(uuid,timestamptz),
 sj_private.require_match_chance(uuid),sj_private.consume_match_chances(uuid) from public,anon,authenticated,service_role;
revoke all on function public.get_daily_match_chances() from public,anon,service_role;
grant execute on function public.get_daily_match_chances() to authenticated;

-- Count games already assigned today on upgrade, including abandoned games.
-- This only initializes the NEW private ledger; existing game rows are untouched.
insert into sj_private.daily_match_chances(match_id,user_id,match_day,charged_at)
select m.id,p.id,sj_private.match_day(t.charged_at),t.charged_at
from public.matches m join public.profiles p on p.id in(m.player1_id,m.player2_id) and not p.is_bot
cross join lateral (select coalesce(m.started_at,m.created_at)-
 case when m.rules_version=2 then interval '3 seconds' else interval '0 seconds' end charged_at) t
where sj_private.match_day(t.charged_at)=sj_private.match_day(clock_timestamp())
 and exists(select 1 from public.match_questions q where q.match_id=m.id)
on conflict do nothing;
insert into sj_private.daily_match_counts(user_id,match_day,used)
select user_id,match_day,least(5,count(*)::int) from sj_private.daily_match_chances
group by user_id,match_day;

create or replace function sj_private.new_match(p1 uuid,p2 uuid,category uuid,topic uuid,mode text)
returns uuid language plpgsql security definer set search_path='' as $$
declare mid uuid; r record; actor record; qid uuid; snap jsonb; correct_rounds int[];
        target int; style text; quant_id uuid; selected_ids uuid[];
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
 selected_ids=sj_private.shared_match_questions(p1,p2,quant_id,mode);
 for r in select generate_series(0,3) round_index loop
  qid=selected_ids[r.round_index+1];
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
 -- Only charge once questions are ready and the official countdown is set.
 perform sj_private.consume_match_chances(mid);
 return mid;
end $$;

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
 perform sj_private.require_match_chance(uid);
 if not sj_private.battle_pool_ready() then raise exception 'NOT_ENOUGH_QUESTIONS'; end if;
 -- One shared lock makes joins take turns, so a join always sees the queue row
 -- of one that finished just before it. Without it, two players pressing Start
 -- at nearly the same instant each miss the other's uncommitted row.
 perform pg_advisory_xact_lock(hashtext('sj_matchmaking_pool'));
 -- A different join may have matched this learner while this call waited
 -- for the pool lock. Recheck before recreating its deleted queue row.
 select id into mid from public.matches
 where (player1_id=uid or player2_id=uid)
   and status in ('pending','in_progress') limit 1;
 if mid is not null then return jsonb_build_object('match_id',mid); end if;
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
 where q.user_id<>uid and sj_private.remaining_match_chances(q.user_id)>0
   and q.category_id is not distinct from mine.category_id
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

create or replace function public.start_bot_match() returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); mine public.matchmaking_queue;
        bot uuid; mid uuid; timeout int;
begin
 perform pg_advisory_xact_lock(hashtext('sj_matchmaking_user_'||uid::text));
 select id into mid from public.matches
 where (player1_id=uid or player2_id=uid)
   and status in ('pending','in_progress') limit 1;
 if mid is not null then return jsonb_build_object('match_id',mid); end if;
 perform sj_private.require_match_chance(uid);
 select * into mine from public.matchmaking_queue where user_id=uid for update;
 if not found then
  select id into mid from public.matches
  where (player1_id=uid or player2_id=uid)
    and status in ('pending','in_progress') limit 1;
  if mid is not null then return jsonb_build_object('match_id',mid); end if;
  raise exception 'NOT_QUEUED';
 end if;
 timeout=coalesce((select (value#>>'{}')::int from public.app_settings
   where key='search_timeout_seconds'),10);
 if now()<mine.joined_at+make_interval(secs=>timeout) then
  raise exception 'SEARCH_NOT_EXPIRED';
 end if;
 bot=sj_private.next_bot_for_player(uid);
 mid=sj_private.new_match(uid,bot,mine.category_id,
  case when mine.joined_at<now()-interval '8 seconds'
    then null else mine.subtopic_id end,'bot');
 return jsonb_build_object('match_id',mid);
end $$;

create or replace function sj_private.pair_waiting() returns int
language plpgsql security definer set search_path='' as $$
declare a public.matchmaking_queue; b public.matchmaking_queue; paired int=0;
begin
 -- Joins hold this lock briefly; the ticker never waits for it.
 if not pg_try_advisory_xact_lock(hashtext('sj_matchmaking_pool')) then return 0; end if;
 -- Expired searches cannot hold up eligible players or abort the ticker.
 delete from public.matchmaking_queue q where sj_private.remaining_match_chances(q.user_id)=0;
 for a in
  select * from public.matchmaking_queue
  where joined_at<clock_timestamp()-interval '700 milliseconds'
    and joined_at>now()-interval '60 seconds'
    and sj_private.remaining_match_chances(user_id)>0
  order by joined_at
 loop
  -- An earlier pairing in this pass may already have taken this player.
  continue when not exists(select 1 from public.matchmaking_queue where user_id=a.user_id);
  select * into b from public.matchmaking_queue q
  where sj_private.remaining_match_chances(q.user_id)>0 and q.user_id<>a.user_id and q.category_id is not distinct from a.category_id
    and (q.subtopic_id is not distinct from a.subtopic_id
      or least(q.joined_at,a.joined_at)<now()-interval '8 seconds')
    and q.joined_at>now()-interval '60 seconds'
    and abs(q.rating-a.rating)<=100+100*floor(extract(epoch from
      (now()-least(q.joined_at,a.joined_at)))/5)
  order by abs(q.rating-a.rating),q.joined_at for update skip locked limit 1;
  if found then
   perform sj_private.new_match(a.user_id,b.user_id,a.category_id,
    case when a.subtopic_id is not distinct from b.subtopic_id
      then a.subtopic_id else null end,'live');
   paired=paired+1;
  end if;
 end loop;
 return paired;
end $$;

commit;
