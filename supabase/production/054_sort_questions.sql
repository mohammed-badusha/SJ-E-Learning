-- One-time step for the live question bank, run inside migration 054 at its
-- "PRODUCTION STEP" line. Questions that fit another syllabus topic move there;
-- the rest are deleted for good, as the academy chose on 2026-12-25.
-- Finished matches and Daily Challenges keep their own copy of each question.
create temp table sorting(prefix text,old_name text,new_name text) on commit drop;
insert into sorting values
 ('d6c50f3d','Geometry','Mensuration'),
 ('026fa7e8','Data Interpretation','Percentages'),
 ('282e9abc','Data Interpretation','Percentages'),
 ('a262d61a','Data Interpretation','Percentages'),
 ('d8063067','Data Interpretation','Averages'),
 ('833f265c','Data Interpretation','Computation of Whole Numbers'),
 ('a415e3c6','Data Interpretation','Computation of Whole Numbers'),
 ('c97becdf','Fundamental Arithmetical Operations','Decimals, Fractions and Relationship Between Numbers'),
 ('f7ee6102','Fundamental Arithmetical Operations','Decimals, Fractions and Relationship Between Numbers'),
 ('d882f777','Fundamental Arithmetical Operations','Percentages'),
 ('73cef516','Profit and Loss','Discount'),
 ('d8677f4a','Profit and Loss','Discount'),
 ('d32ddb5c','Profit and Loss','Discount'),
 ('c94cc7b4','Grammar','Improvement of Sentences'),
 ('16ec3d0e','Grammar','Fill in the Blanks'),('59216321','Grammar','Fill in the Blanks'),
 ('7278d885','Grammar','Fill in the Blanks'),('738ee0ca','Grammar','Fill in the Blanks'),
 ('80cf3bdf','Grammar','Fill in the Blanks'),('9a996acf','Grammar','Fill in the Blanks'),
 ('b6ba6e90','Grammar','Fill in the Blanks'),('bc54e02a','Grammar','Fill in the Blanks'),
 ('ed8f724d','Grammar','Fill in the Blanks'),
 ('1336fe74','Algebra',null),('1da9e328','Algebra',null),('42eb5252','Algebra',null),
 ('50e01d53','Algebra',null),('59464a40','Algebra',null),('cafe390e','Algebra',null),
 ('fdd0fe59','Algebra',null),
 ('0e088077','Geometry',null),('c8f4d46c','Geometry',null),('caa901bc','Geometry',null),
 ('dfb26208','Geometry',null),('eec2e0d0','Geometry',null),
 ('1b2a0294','Trigonometry',null),('2d2b1a8a','Trigonometry',null),('4c73eb7d','Trigonometry',null),
 ('b367a93d','Trigonometry',null),('d0da656f','Trigonometry',null),('ee709bc6','Trigonometry',null),
 ('27e4f9e6','Surds & Indices',null),('49f3a33c','Surds & Indices',null),('8304f158','Surds & Indices',null),
 ('89d99aa7','Surds & Indices',null),('bfcfc368','Surds & Indices',null),('ea7919e8','Surds & Indices',null);

create temp table sorted on commit drop as
select q.id,q.category_id,w.new_name,
 (select t.id from public.subtopics t where t.category_id=q.category_id and t.name=w.new_name and t.is_active) new_topic
from sorting w join public.subtopics s on s.name=w.old_name
join public.questions q on q.subtopic_id=s.id and left(q.id::text,8)=w.prefix;

do $$
declare removed uuid[]; day date; days date[]; n int;
begin
 if (select count(*) from sorted)<>47 or (select count(distinct id) from sorted)<>47
    or exists(select 1 from sorted where new_name is not null and new_topic is null)
 then raise exception 'SYLLABUS_QUESTIONS_CHANGED'; end if;
 -- Nothing else may sit in a topic that is about to be switched off.
 if exists(select 1 from public.questions q join public.subtopics s on s.id=q.subtopic_id
  where s.name in ('Algebra','Geometry','Trigonometry','Data Interpretation','Surds & Indices','Grammar','Vocabulary')
   and not exists(select 1 from sorted x where x.id=q.id))
 then raise exception 'SYLLABUS_UNSORTED_QUESTIONS'; end if;

 update public.questions q set subtopic_id=x.new_topic from sorted x where x.id=q.id and x.new_topic is not null;
 get diagnostics n=row_count;
 if n<>23 then raise exception 'SYLLABUS_MOVE_COUNT %',n; end if;

 removed=array(select id from sorted where new_name is null);
 -- A coming Daily Challenge nobody has started gets a fresh set below.
 days=array(select c.challenge_date from public.daily_challenges c
  where c.challenge_date>(now() at time zone 'Asia/Kolkata')::date
   and not exists(select 1 from public.daily_attempts a where a.challenge_id=c.id)
   and exists(select 1 from public.daily_challenge_questions d where d.challenge_id=c.id and d.question_id=any(removed)));
 delete from public.daily_challenges where challenge_date=any(days);

 update public.question_reports r set question_snapshot=coalesce(r.question_snapshot,q.question_text)
 from public.questions q where q.id=r.question_id and q.id=any(removed);
 update public.match_questions set question_id=null where question_id=any(removed);
 update public.daily_challenge_questions set question_id=null where question_id=any(removed);
 delete from public.questions where id=any(removed);
 get diagnostics n=row_count;
 if n<>24 then raise exception 'SYLLABUS_DELETE_COUNT %',n; end if;
 foreach day in array days loop perform sj_private.generate_daily(day); end loop;
end $$;
