-- Select a match's four questions with one eligibility/ranking pass when
-- neither player's cycle can roll over during the draw. At a cycle boundary,
-- retain the existing sequential selector: its priorities can change after a
-- reshuffle. Callers must hold the existing ordered player advisory locks.
begin;

create function sj_private.shared_match_questions(p1 uuid,p2 uuid,subject_id uuid,match_mode text)
returns uuid[] language plpgsql security definer set search_path='' as $$
declare first_cycle public.player_question_cycles; second_cycle public.player_question_cycles;
        cycle public.player_question_cycles; first_unused uuid[]; second_unused uuid[];
        selected_ids uuid[]='{}'::uuid[]; selected uuid; newly_seen uuid[];
        unused_ids uuid[]; remaining_ids uuid[]; player_number int; round_number int;
begin
 first_cycle=sj_private.prepare_question_cycle(p1,subject_id);
 first_unused=coalesce(first_cycle.question_ids[first_cycle.next_index+1:cardinality(first_cycle.question_ids)],'{}'::uuid[]);
 if match_mode<>'bot' then
  second_cycle=sj_private.prepare_question_cycle(p2,subject_id);
  second_unused=coalesce(second_cycle.question_ids[second_cycle.next_index+1:cardinality(second_cycle.question_ids)],'{}'::uuid[]);
 end if;

 if cardinality(first_unused)<4 or (match_mode<>'bot' and cardinality(second_unused)<4) then
  for round_number in 1..4 loop
   selected=sj_private.shared_match_question(p1,p2,subject_id,match_mode,selected_ids);
   selected_ids=array_append(selected_ids,selected);
  end loop;
  return selected_ids;
 end if;

 if match_mode='bot' then
  -- Preserve the learner's shuffled tail order; no bot bag is advanced.
  selected_ids=first_unused[1:4];
 else
  -- Group the two bags in one pass. A join between parameterized unnests can
  -- become a quadratic nested loop when PostgreSQL underestimates their size.
  -- Priorities of the remaining candidates cannot change before a
  -- cycle reset, so one random ranking has the same without-replacement
  -- distribution as four consecutive ranked draws.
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
  select array_agg(id order by priority,draw) into selected_ids from (
   select valid.id,
    case when bag.first_unused and bag.second_unused then 0
         when bag.first_unused or bag.second_unused then 1 else 2 end priority,
    random() draw
   from bags bag
   -- Keep eligibility as an indexed lookup per grouped ID, including for a
   -- cached generic plan. OFFSET 0 prevents flattening this lateral lookup
   -- into another badly estimated, repeated scan of a whole bag.
   cross join lateral (
    select q.id from public.questions q
    where q.id=bag.id and q.category_id=subject_id and q.status='published'
      and (select count(*) from public.question_options o where o.question_id=q.id)=4
    offset 0
   ) valid
   where exists(select 1 from public.categories c where c.id=subject_id and c.is_active)
   order by priority,draw limit 4
  ) chosen;
 end if;
 if coalesce(cardinality(selected_ids),0)<>4 then raise exception 'NOT_ENOUGH_QUESTIONS'; end if;

 -- Match the old per-question marking exactly: append newly seen questions
 -- in round order, leave already seen questions alone, and retain tail order.
 -- At least four unused entries at entry means no reset is needed here.
 for player_number in 1..(case when match_mode='live' then 2 else 1 end) loop
  if player_number=1 then cycle=first_cycle; unused_ids=first_unused;
  else cycle=second_cycle; unused_ids=second_unused; end if;
  select coalesce(array_agg(id order by position),'{}'::uuid[]) into newly_seen
  from unnest(selected_ids) with ordinality chosen(id,position) where id=any(unused_ids);
  select coalesce(array_agg(id order by position),'{}'::uuid[]) into remaining_ids
  from unnest(unused_ids) with ordinality saved(id,position) where id<>all(selected_ids);
  update public.player_question_cycles
  set question_ids=coalesce(cycle.question_ids[1:cycle.next_index],'{}'::uuid[])||newly_seen||remaining_ids,
      next_index=cycle.next_index+cardinality(newly_seen),updated_at=now()
  where user_id=cycle.user_id and category_id=subject_id;
 end loop;
 return selected_ids;
end $$;
revoke all on function sj_private.shared_match_questions(uuid,uuid,uuid,text) from public,anon,authenticated;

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
 return mid;
end $$;

commit;
