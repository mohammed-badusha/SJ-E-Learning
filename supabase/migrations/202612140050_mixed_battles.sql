-- A 1v1 battle asks one question from each of four subjects, always in this
-- order: Reasoning (40s), Maths (40s), General Awareness (15s), English (15s).
-- The questions and the bot's answer times are random. The Daily Challenge,
-- which follows public.battle_rounds in its own order, is unchanged.
begin;

create or replace function sj_private.battle_pool_ready() returns boolean
language sql stable security definer set search_path='' as $$
 select count(*)=4
 from unnest(array['reasoning','quant','general-awareness','english']) wanted(slug)
 where exists(
  select 1 from public.categories c
  join public.questions q on q.category_id=c.id and q.status='published'
  where c.slug=wanted.slug and c.is_active
    and (select count(*) from public.question_options o where o.question_id=q.id)=4)
$$;
revoke all on function sj_private.battle_pool_ready() from public,anon,authenticated;

-- One question from a subject, from the players' shuffle bags. A prepared bag
-- always has an unused question, so no round-boundary fallback is needed.
-- Callers must hold the existing ordered player advisory locks.
create function sj_private.next_match_question(p1 uuid,p2 uuid,subject_id uuid,match_mode text)
returns uuid language plpgsql security definer set search_path='' as $$
declare first_cycle public.player_question_cycles; second_cycle public.player_question_cycles;
        selected uuid;
begin
 first_cycle=sj_private.prepare_question_cycle(p1,subject_id);
 if match_mode='bot' then
  selected=first_cycle.question_ids[first_cycle.next_index+1];
 else
  second_cycle=sj_private.prepare_question_cycle(p2,subject_id);
  -- Group both bags in one pass; searching one array inside the other would
  -- grow with the square of the question bank.
  with bags as materialized (
   select id,bool_or(player=1 and unused) first_unused,
             bool_or(player=2 and unused) second_unused
   from (
    select id,1 player,position>first_cycle.next_index unused
    from unnest(first_cycle.question_ids) with ordinality a(id,position)
    union all
    select id,2 player,position>second_cycle.next_index unused
    from unnest(second_cycle.question_ids) with ordinality b(id,position)
   ) entries group by id having bool_or(player=1) and bool_or(player=2)
  )
  select valid.id into selected from bags bag
  cross join lateral (
   select q.id from public.questions q
   where q.id=bag.id and q.category_id=subject_id and q.status='published'
     and (select count(*) from public.question_options o where o.question_id=q.id)=4
   offset 0
  ) valid
  order by case when bag.first_unused and bag.second_unused then 0
                when bag.first_unused or bag.second_unused then 1 else 2 end,
           random()
  limit 1;
 end if;
 if selected is null then raise exception 'NOT_ENOUGH_QUESTIONS'; end if;
 perform sj_private.mark_question_seen(p1,subject_id,selected);
 if match_mode='live' then perform sj_private.mark_question_seen(p2,subject_id,selected); end if;
 return selected;
end $$;
revoke all on function sj_private.next_match_question(uuid,uuid,uuid,text) from public,anon,authenticated;

-- A new random time for every question: Reasoning and Maths (40s rounds) 25-38s,
-- General Awareness and English (15s rounds) 9-13s. The bot always answers
-- inside these windows, right or wrong.
create or replace function sj_private.bot_response_ms(style text, duration_seconds int, will_be_correct boolean)
returns int language plpgsql volatile set search_path='' as $$
begin
 if duration_seconds=40 then
  return 25000+floor(random()*13000)::int;
 elsif duration_seconds=15 then
  return 9000+floor(random()*4000)::int;
 end if;
 return floor(duration_seconds*1000*(0.6+random()*0.3))::int;
end $$;
revoke all on function sj_private.bot_response_ms(text,int,boolean) from public,anon,authenticated;

create or replace function sj_private.new_match(p1 uuid,p2 uuid,category uuid,topic uuid,mode text)
returns uuid language plpgsql security definer set search_path='' as $$
declare mid uuid; r record; actor record; qid uuid; snap jsonb; correct_rounds int[];
        target int; style text; ready_at timestamptz;
begin
 for actor in select id from public.profiles where id in(p1,p2) and not is_bot order by id loop
  perform pg_advisory_xact_lock(hashtext('sj_question_player_'||actor.id::text));
 end loop;
 if not sj_private.battle_pool_ready() then raise exception 'NOT_ENOUGH_QUESTIONS'; end if;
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
 for r in
  select (wanted.position-1)::int round_index,c.id subject_id,b.duration_seconds
  from unnest(array['reasoning','quant','general-awareness','english'])
       with ordinality wanted(slug,position)
  join public.categories c on c.slug=wanted.slug and c.is_active
  join public.battle_rounds b on b.subject_slug=wanted.slug
  order by wanted.position
 loop
  qid=sj_private.next_match_question(p1,p2,r.subject_id,mode);
  snap=sj_private.question_snapshot(qid)||jsonb_build_object('time_limit_seconds',r.duration_seconds);
  insert into public.match_questions(match_id,question_index,question_id,snapshot,option_order)
  values(mid,r.round_index,qid,snap,snap->'options');
  if mode='bot' then
   insert into public.bot_plans(match_id,question_index,will_be_correct,response_ms)
   values(mid,r.round_index,r.round_index=any(correct_rounds),
          sj_private.bot_response_ms(style,r.duration_seconds,r.round_index=any(correct_rounds)));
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
revoke all on function sj_private.new_match(uuid,uuid,uuid,uuid,text) from public,anon,authenticated;

commit;
