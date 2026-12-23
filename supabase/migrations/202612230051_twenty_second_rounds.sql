-- General Awareness and English questions get 20 seconds everywhere: 1v1
-- battles, the Daily Challenge and practice. Reasoning and Maths are unchanged,
-- and the bot still answers General Awareness and English in 9-13 seconds.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';

-- Hold the upcoming challenges first, so nobody can start one while its timers
-- change. A challenge that someone already started keeps its saved timers.
select id from public.daily_challenges
where rules_version=2 and challenge_date>=(now() at time zone 'Asia/Kolkata')::date
order by id for update;

update public.battle_rounds set duration_seconds=20
where subject_slug in ('general-awareness','english');

create or replace function sj_private.validate_four_question_daily() returns trigger
language plpgsql security definer set search_path='' as $$
declare cid uuid; rule int; day date; upcoming boolean;
begin
 if tg_table_name='daily_challenges' then
  cid=new.id;
 elsif tg_op='DELETE' then
  cid=old.challenge_id;
 else
  cid=new.challenge_id;
 end if;
 select rules_version,challenge_date into rule,day from public.daily_challenges where id=cid;
 -- Timers may only differ from the current rules once a challenge is in use.
 upcoming=day>=(now() at time zone 'Asia/Kolkata')::date
  and not exists(select 1 from public.daily_attempts where challenge_id=cid);
 if rule=2 and (
  (select count(*) from public.daily_challenge_questions where challenge_id=cid)<>4
  or exists(
   select 1 from public.battle_rounds b
   left join public.categories c on c.slug=b.subject_slug
   left join public.daily_challenge_questions q
    on q.challenge_id=cid and q.question_index=b.round_index
   where q.id is null or (q.snapshot->>'category_id')::uuid is distinct from c.id
    or (upcoming and (q.snapshot->>'time_limit_seconds')::int is distinct from b.duration_seconds)
  )
 ) then raise exception 'FOUR_SUBJECT_QUESTIONS_REQUIRED'; end if;
 return null;
end $$;
revoke all on function sj_private.validate_four_question_daily() from public,anon,authenticated;

update public.daily_challenge_questions q
set snapshot=q.snapshot||jsonb_build_object('time_limit_seconds',b.duration_seconds)
from public.daily_challenges c, public.battle_rounds b
where c.id=q.challenge_id and c.rules_version=2 and b.round_index=q.question_index
  and b.subject_slug in ('general-awareness','english')
  and c.challenge_date>=(now() at time zone 'Asia/Kolkata')::date
  and not exists(select 1 from public.daily_attempts a where a.challenge_id=c.id);

create or replace function sj_private.bot_response_ms(style text, duration_seconds int, will_be_correct boolean)
returns int language plpgsql volatile set search_path='' as $$
begin
 if duration_seconds=40 then
  return 25000+floor(random()*13000)::int;
 elsif duration_seconds in (15,20) then
  return 9000+floor(random()*4000)::int;
 end if;
 return floor(duration_seconds*1000*(0.6+random()*0.3))::int;
end $$;
revoke all on function sj_private.bot_response_ms(text,int,boolean) from public,anon,authenticated;

-- Practice reads the timer saved on each question. Both ways of adding a
-- question write 15, so the subject decides here instead.
create function sj_private.set_question_time() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.categories where id=new.category_id
           and slug in ('general-awareness','english')) then
  new.time_limit_seconds=20;
 end if;
 return new;
end $$;
revoke all on function sj_private.set_question_time() from public,anon,authenticated;
create trigger set_question_time before insert or update of time_limit_seconds,category_id on public.questions
for each row execute function sj_private.set_question_time();

update public.questions q set time_limit_seconds=20
from public.categories c
where c.id=q.category_id and c.slug in ('general-awareness','english') and q.time_limit_seconds<>20;

commit;
