-- Players who start a battle at the same moment must still meet.
--
-- 1. Joins now take turns on one short lock, so the later join always sees the
--    earlier one's committed queue row.
-- 2. The one-second match ticker also pairs players who are already waiting, so
--    a missed pairing is fixed within a second instead of ending in a bot match,
--    and the widening rating window works for players who keep waiting.
begin;

create or replace function sj_private.pair_waiting() returns int
language plpgsql security definer set search_path='' as $$
declare a public.matchmaking_queue; b public.matchmaking_queue; paired int=0;
begin
 -- Joins hold this lock briefly; the ticker never waits for it.
 if not pg_try_advisory_xact_lock(hashtext('sj_matchmaking_pool')) then return 0; end if;
 for a in
  select * from public.matchmaking_queue
  where joined_at<clock_timestamp()-interval '700 milliseconds'
    and joined_at>now()-interval '60 seconds'
  order by joined_at
 loop
  -- An earlier pairing in this pass may already have taken this player.
  continue when not exists(select 1 from public.matchmaking_queue where user_id=a.user_id);
  select * into b from public.matchmaking_queue q
  where q.user_id<>a.user_id and q.category_id is not distinct from a.category_id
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
revoke all on function sj_private.pair_waiting() from public,anon,authenticated;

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
 -- One shared lock makes joins take turns, so a join always sees the queue row
 -- of one that finished just before it. Without it, two players pressing Start
 -- at nearly the same instant each miss the other's uncommitted row.
 perform pg_advisory_xact_lock(hashtext('sj_matchmaking_pool'));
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
 begin
  perform sj_private.pair_waiting();
 exception when others then
  raise warning 'PAIR_WAITING_RETRY state=%',sqlstate;
 end;
 delete from public.matchmaking_queue where joined_at<now()-interval '60 seconds';
end $$;

commit;
