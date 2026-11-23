-- Keep one active pairing per learner when simultaneous joins wait on the pool lock.
begin;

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

commit;
