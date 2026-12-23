-- Topic tests: ten questions from one topic against a single clock. Questions
-- do not repeat until the learner has finished the whole topic. The score is
-- only for the learner: no XP, trophies or leaderboard changes.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';

-- One row per learner and topic holds the progress and the latest test, so
-- storage stays bounded however many tests are taken.
create table public.topic_tests (
 user_id uuid not null references public.profiles(id) on delete cascade,
 subtopic_id uuid not null references public.subtopics(id) on delete cascade,
 seen uuid[] not null default '{}'::uuid[],
 best_score int,
 attempt_id uuid,
 questions jsonb not null default '[]'::jsonb,
 answers jsonb not null default '[]'::jsonb,
 correct_count int,
 is_new_best boolean not null default false,
 started_at timestamptz,
 deadline_at timestamptz,
 completed_at timestamptz,
 updated_at timestamptz not null default now(),
 primary key(user_id,subtopic_id)
);
create index topic_tests_topic on public.topic_tests(subtopic_id);
create unique index topic_tests_attempt on public.topic_tests(attempt_id);
alter table public.topic_tests enable row level security;
revoke all on public.topic_tests from public,anon,authenticated;

-- Deleting an account keeps an anonymised profile, so clear this explicitly.
create or replace function sj_private.clear_deleted_player_cycle() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 delete from public.player_bot_cycles where user_id=new.id;
 delete from public.player_question_cycles where user_id=new.id;
 delete from public.topic_tests where user_id=new.id;
 return new;
end $$;
revoke all on function sj_private.clear_deleted_player_cycle() from public,anon,authenticated;

create function sj_private.topic_questions(topic uuid) returns setof uuid
language sql stable security definer set search_path='' as $$
 select q.id from public.questions q
 join public.subtopics s on s.id=q.subtopic_id and s.is_active
 join public.categories c on c.id=q.category_id and c.is_active
 where q.subtopic_id=topic and q.status='published'
  and (select count(*) from public.question_options o where o.question_id=q.id)=4
$$;

-- Ten questions at 20 seconds, or seven minutes for Maths and Reasoning.
create function sj_private.topic_test_seconds(subject_slug text) returns int
language sql immutable set search_path='' as $$
 select case when subject_slug in ('general-awareness','english') then 200 else 420 end
$$;

-- Score the test in this row and file its questions as done.
create function sj_private.finish_topic_test(player uuid,topic uuid) returns void
language plpgsql security definer set search_path='' as $$
declare t public.topic_tests; asked uuid[]; right_count int; round_done boolean;
begin
 select * into t from public.topic_tests where user_id=player and subtopic_id=topic for update;
 select array_agg((q->>'id')::uuid order by n),
        count(*) filter(where q->>'correct_option_id'=t.answers->>(n-1)::int)
 into asked,right_count
 from jsonb_array_elements(t.questions) with ordinality list(q,n);
 -- Once every question was already done, this test begins the next round.
 round_done=not exists(select 1 from sj_private.topic_questions(topic) id where not id=any(t.seen));
 update public.topic_tests set
  seen=case when round_done then asked else array(select distinct unnest(t.seen||asked)) end,
  correct_count=right_count,
  is_new_best=right_count>coalesce(t.best_score,0),
  best_score=greatest(right_count,t.best_score),
  completed_at=least(now(),t.deadline_at),updated_at=now()
 where user_id=player and subtopic_id=topic;
end $$;

create function public.get_topic_tests() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare uid uuid=sj_private.require_player();
begin
 return (with counts as (
  select s.id,s.category_id,s.name,s.sort_order,count(ready.id)::int questions,
         count(ready.id) filter(where ready.id=any(t.seen))::int done,t.best_score,
         coalesce(t.completed_at is null and t.deadline_at>now(),false) in_progress
  from public.subtopics s
  left join public.topic_tests t on t.subtopic_id=s.id and t.user_id=uid
  left join lateral sj_private.topic_questions(s.id) ready(id) on true
  where s.is_active
  group by s.id,t.user_id,t.subtopic_id
 )
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'slug',c.slug,
   'seconds',sj_private.topic_test_seconds(c.slug),
   'topics',(select coalesce(jsonb_agg(jsonb_build_object('id',k.id,'name',k.name,
      'question_count',k.questions,'done_count',k.done,'best_score',k.best_score,
      'in_progress',k.in_progress) order by k.questions<10,k.sort_order,k.name),'[]')
     from counts k where k.category_id=c.id)) order by c.sort_order),'[]')
 from public.categories c where c.is_active);
end $$;

-- Starts a test, or returns the one still running for this topic.
create function public.start_topic_test(topic_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); t public.topic_tests; subject text; last_asked uuid[];
        picked uuid[]; started timestamptz; seconds int;
begin
 perform sj_private.rate_limit('topic_test_start',30);
 select c.slug into subject from public.subtopics s join public.categories c on c.id=s.category_id
 where s.id=topic_id and s.is_active and c.is_active;
 if subject is null then raise exception 'TOPIC_UNAVAILABLE'; end if;
 seconds=sj_private.topic_test_seconds(subject);
 insert into public.topic_tests(user_id,subtopic_id) values(uid,topic_id) on conflict do nothing;
 select * into t from public.topic_tests where user_id=uid and subtopic_id=topic_id for update;

 if t.attempt_id is null or t.completed_at is not null or t.deadline_at<=now() then
  -- Time ran out while away: keep the answers that were saved. A test left
  -- without any answer is dropped, and its questions stay unused.
  if t.attempt_id is not null and t.completed_at is null
     and exists(select 1 from jsonb_array_elements(t.answers) a where a<>'null'::jsonb) then
   perform sj_private.finish_topic_test(uid,topic_id);
   select * into t from public.topic_tests where user_id=uid and subtopic_id=topic_id;
  end if;
  last_asked=array(select (q->>'id')::uuid from jsonb_array_elements(t.questions) q);
  -- Unused questions first. Older ones only fill the gap, and the latest
  -- test's questions come back last.
  picked=array(select id from sj_private.topic_questions(topic_id) id
   order by id=any(t.seen),(id=any(t.seen) and id=any(last_asked)),random() limit 10);
  if cardinality(picked)<10 then raise exception 'NOT_ENOUGH_QUESTIONS'; end if;
  started=clock_timestamp();
  update public.topic_tests set attempt_id=gen_random_uuid(),
   questions=(select jsonb_agg(sj_private.question_snapshot(id) order by random()) from unnest(picked) id),
   answers=(select jsonb_agg(null::text) from generate_series(1,10)),
   correct_count=null,is_new_best=false,started_at=started,
   deadline_at=started+make_interval(secs=>seconds),completed_at=null,updated_at=started
  where user_id=uid and subtopic_id=topic_id returning * into t;
 end if;

 return jsonb_build_object('attempt_id',t.attempt_id,'total_seconds',seconds,
  'remaining_ms',greatest(0,floor(extract(epoch from t.deadline_at-clock_timestamp())*1000))::int,
  'answers',t.answers,
  'questions',(select jsonb_agg(sj_private.safe_question(q) order by n)
               from jsonb_array_elements(t.questions) with ordinality list(q,n)));
end $$;

-- Saves answers while the test runs, or finishes it and returns the result.
-- Sending the same finished test again returns the same result.
create function public.submit_topic_test(attempt_id uuid,answers jsonb,finish boolean default true) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); t public.topic_tests; total int;
begin
 perform sj_private.rate_limit('topic_test_submit',60);
 select * into t from public.topic_tests x
 where x.attempt_id=submit_topic_test.attempt_id and x.user_id=uid for update;
 if not found then raise exception 'ATTEMPT_NOT_FOUND'; end if;
 total=jsonb_array_length(t.questions);
 if t.completed_at is null then
  if answers is null or jsonb_typeof(answers)<>'array' or jsonb_array_length(answers)<>total
     or exists(select 1 from jsonb_array_elements(answers) with ordinality given(a,n)
       where a<>'null'::jsonb and not exists(
        select 1 from jsonb_array_elements(t.questions->(n-1)::int->'options') o where o->'id'=a))
  then raise exception 'INVALID_ANSWERS'; end if;
  -- Two minutes for a slow connection; after that only saved answers count.
  if now()<=t.deadline_at+interval '2 minutes' then
   update public.topic_tests x set answers=submit_topic_test.answers,updated_at=now()
   where x.user_id=uid and x.subtopic_id=t.subtopic_id;
  end if;
  if not finish then return jsonb_build_object('saved',true); end if;
  perform sj_private.finish_topic_test(uid,t.subtopic_id);
  select * into t from public.topic_tests x where x.user_id=uid and x.subtopic_id=t.subtopic_id;
 end if;
 return (select jsonb_build_object('attempt_id',t.attempt_id,'total',total,
   'correct_count',t.correct_count,
   'skipped_count',(select count(*) from jsonb_array_elements(t.answers) a where a='null'::jsonb),
   'best_score',t.best_score,'is_new_best',t.is_new_best,
   'time_taken_seconds',round(extract(epoch from t.completed_at-t.started_at))::int,
   'question_count',count(*),'done_count',count(*) filter(where id=any(t.seen)),
   'questions',(select jsonb_agg(q||jsonb_build_object('question_index',n-1,
      'selected_option_id',t.answers->(n-1)::int,
      'is_correct',coalesce(q->>'correct_option_id'=t.answers->>(n-1)::int,false)) order by n)
     from jsonb_array_elements(t.questions) with ordinality list(q,n)))
  from sj_private.topic_questions(t.subtopic_id) id);
end $$;

revoke all on function sj_private.topic_questions(uuid),sj_private.topic_test_seconds(text),
 sj_private.finish_topic_test(uuid,uuid) from public,anon,authenticated;
revoke all on function public.get_topic_tests(),public.start_topic_test(uuid),
 public.submit_topic_test(uuid,jsonb,boolean) from public,anon,authenticated;
grant execute on function public.get_topic_tests(),public.start_topic_test(uuid),
 public.submit_topic_test(uuid,jsonb,boolean) to authenticated;
commit;
