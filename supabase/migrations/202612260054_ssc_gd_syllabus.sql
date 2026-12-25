-- Topics follow the official SSC GD syllabus. A topic that only changes its
-- name keeps its id, so questions, videos and test progress stay with it.
-- Topics outside the syllabus are switched off, not removed.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';

create temp table syllabus(slug text,name text,previous text,sort_order int) on commit drop;
insert into syllabus
select slug,trim(split_part(entry,'<',1)),nullif(trim(split_part(entry,'<',2)),''),(position-1)::int
from (values
 ('quant',array['Number Systems < Number System','Computation of Whole Numbers',
  'Decimals, Fractions and Relationship Between Numbers',
  'Fundamental Arithmetical Operations < Simplification','Percentages < Percentage',
  'Ratio and Proportion < Ratio & Proportion','Averages < Average',
  'Interest < Simple & Compound Interest','Profit and Loss < Profit & Loss','Discount','Mensuration',
  'Time and Distance < Time, Speed & Distance','Ratio and Time','Time and Work < Time & Work']),
 ('reasoning',array['Analogies < Analogy','Similarities and Differences < Classification',
  'Spatial Visualization < Paper Folding & Cutting','Spatial Orientation < Direction Sense',
  'Visual Memory','Discrimination','Observation','Relationship Concepts < Blood Relations',
  'Arithmetical Reasoning < Mathematical Operations','Figural Classification',
  'Number and Letter Series < Series','Non-Verbal Series','Coding and Decoding < Coding-Decoding']),
 -- Static GK is an extra the academy keeps for its general video.
 ('general-awareness',array['History < Indian History','Culture','Geography','Economic Scene < Economics',
  'General Polity','Indian Constitution < Indian Polity','Scientific Research < Physics','Sports',
  'Current Affairs','Static GK']),
 ('english',array['Spot the Error','Fill in the Blanks','Idioms and Phrases < Idioms & Phrases',
  'One Word Substitution','Improvement of Sentences < Sentence Correction',
  'Active/Passive Voice of Verbs < Active & Passive Voice','Shuffling of Sentence Parts',
  'Shuffling of Sentences in a Passage','Spellings/Detecting Misspelt Words < Spelling Errors',
  'Cloze Passage < Cloze Test','Conversion into Direct/Indirect Narration < Direct & Indirect Speech',
  'Synonyms, Homonyms and Antonyms < Synonyms & Antonyms','Reading Comprehension < Comprehension'])
) catalog(slug,entries) cross join lateral unnest(entries) with ordinality list(entry,position);

update public.subtopics s set name=w.name
from syllabus w join public.categories c on c.slug=w.slug
where s.category_id=c.id and s.name=w.previous;

insert into public.subtopics(category_id,name,sort_order)
select c.id,w.name,w.sort_order from syllabus w join public.categories c on c.slug=w.slug
on conflict(category_id,name) do update set sort_order=excluded.sort_order,is_active=true;

-- These old topics fit inside one syllabus topic, questions and videos alike.
create temp table merged on commit drop as
select old.id old_id,new.id new_id
from (values ('english','Vocabulary','Synonyms, Homonyms and Antonyms'),
             ('general-awareness','Chemistry','Scientific Research'),
             ('general-awareness','Biology','Scientific Research')) m(slug,old_name,new_name)
join public.categories c on c.slug=m.slug
join public.subtopics old on old.category_id=c.id and old.name=m.old_name
join public.subtopics new on new.category_id=c.id and new.name=m.new_name;
update public.questions q set subtopic_id=m.new_id from merged m where q.subtopic_id=m.old_id;
update public.videos v set subtopic_id=m.new_id from merged m where v.subtopic_id=m.old_id
 and not exists(select 1 from public.videos x where x.subtopic_id=m.new_id and x.youtube_id=v.youtube_id);

-- PRODUCTION STEP: supabase/production/054_sort_questions.sql runs here.

-- A topic that still holds a video stays on, so the video can be reached.
create temp table retired on commit drop as
select s.id from (values
 ('quant',array['Algebra','Geometry','Trigonometry','Data Interpretation','Surds & Indices']),
 ('reasoning',array['Syllogism','Venn Diagrams','Seating Arrangement','Puzzles','Mirror & Water Image',
  'Statement & Conclusion','Missing Number']),
 ('general-awareness',array['Chemistry','Biology','Computer Awareness','Awards & Honours',
  'Books & Authors','Important Days']),
 ('english',array['Vocabulary','Grammar'])) r(slug,names)
join public.categories c on c.slug=r.slug
join public.subtopics s on s.category_id=c.id and s.name=any(r.names)
where not exists(select 1 from public.videos v where v.subtopic_id=s.id);
update public.matchmaking_queue set subtopic_id=null where subtopic_id in(select id from retired);
-- Battles and the Daily Challenge pick by subject, so a switched-off topic's
-- questions must leave the pool too.
update public.questions set status='archived'
where status<>'archived' and subtopic_id in(select id from retired);
update public.subtopics set is_active=false where id in(select id from retired);

-- "Time & Work", "Time and Work" and "time-and-work" are the same name.
create or replace function sj_private.normalize_import_name(raw text) returns text
language sql immutable set search_path='' as $$
  select regexp_replace(regexp_replace(lower(coalesce(raw,'')),'\mand\M','','g'),'[^a-z0-9]','','g')
$$;

create or replace function sj_private.resolve_import_name(raw text, parent uuid default null) returns uuid
language plpgsql stable security definer set search_path='' as $$
declare key text=sj_private.normalize_import_name(raw); resolved uuid; best int; runner_up int; allowance int;
begin
 if key='' then return null; end if;
 -- Explicit common names are safer than guessing across similarly named
 -- topics. Names used before the syllabus change keep older files working.
 if parent is null then
  key=case
   when key in ('math','maths','mathematics','elementarymathematics','quant','quantitative','quantitativeaptitude') then 'quantitativeaptitude'
   when key in ('gk','generalknowledge','generalscience','ga','generalknowledgegeneralawareness') then 'generalawareness'
   when key in ('reason','logicalreasoning','generalintelligencereasoning') then 'reasoning'
   else key end;
  select id into resolved from public.categories c where c.is_active and
    (sj_private.normalize_import_name(c.name)=key or sj_private.normalize_import_name(c.slug)=key) limit 1;
 else
  select id into resolved from public.subtopics s where s.category_id=parent and s.is_active
    and sj_private.normalize_import_name(s.name)=key limit 1;
  if resolved is null then
   key=case
    when key='numbersystem' then 'numbersystems'
    when key='wholenumbers' then 'computationofwholenumbers'
    when key in ('decimals','fractions','decimalsfractions','decimalsfractionsrelationshipbetweennumbers',
     'decimalsfractionstherelationshipbetweennumbers') then 'decimalsfractionsrelationshipbetweennumbers'
    when key in ('simplification','arithmeticaloperations') then 'fundamentalarithmeticaloperations'
    when key='percentage' then 'percentages'
    when key='ratio' then 'ratioproportion'
    when key='average' then 'averages'
    when key in ('si','ci','sici','simpleinterest','compoundinterest','simplecompoundinterest') then 'interest'
    when key='discounts' then 'discount'
    when key in ('speeddistance','timespeeddistance') then 'timedistance'
    when key='analogy' then 'analogies'
    when key in ('classification','oddoneout') then 'similaritiesdifferences'
    when key='paperfoldingcutting' then 'spatialvisualization'
    when key in ('direction','directions','directionsense') then 'spatialorientation'
    when key in ('bloodrelation','bloodrelations') then 'relationshipconcepts'
    when key='mathematicaloperations' then 'arithmeticalreasoning'
    when key in ('figureclassification','figuresclassification') then 'figuralclassification'
    when key in ('series','numberseries','arithmeticnumberseries','letterseries','alphabetseries') then 'numberletterseries'
    when key='indianhistory' then 'history'
    when key in ('artculture','indianculture') then 'culture'
    when key in ('economics','economy','indianeconomy') then 'economicscene'
    when key='polity' then 'generalpolity'
    when key in ('indianpolity','constitution') then 'indianconstitution'
    when key in ('physics','chemistry','biology','science','generalscience') then 'scientificresearch'
    when key='currentevents' then 'currentaffairs'
    when key in ('errorspotting','spottingerror','spottingerrors') then 'spottheerror'
    when key in ('sentencecorrection','sentenceimprovement') then 'improvementofsentences'
    when key='activepassivevoice' then 'activepassivevoiceofverbs'
    when key='parajumbles' then 'shufflingofsentencesinapassage'
    when key in ('spelling','spellings','spellingerrors') then 'spellingsdetectingmisspeltwords'
    when key='clozetest' then 'clozepassage'
    when key in ('directindirectspeech','directindirectnarration') then 'conversionintodirectindirectnarration'
    when key in ('vocabulary','synonyms','antonyms','homonyms','synonymsantonyms','synonymshomonymsantonyms') then 'synonymshomonymsantonyms'
    when key='comprehension' then 'readingcomprehension'
    else key end;
   select id into resolved from public.subtopics s where s.category_id=parent and s.is_active
     and sj_private.normalize_import_name(s.name)=key limit 1;
  end if;
 end if;
 if resolved is not null then return resolved; end if;
 allowance=case when length(key)<6 then 1 when length(key)<12 then 2 else 3 end;
 if parent is null then
   select id,distance into resolved,best from
     (select c.id,sj_private.name_distance(key,sj_private.normalize_import_name(c.name)) distance
      from public.categories c where c.is_active order by distance,c.id limit 1) ranked;
   select min(sj_private.name_distance(key,sj_private.normalize_import_name(c.name))) into runner_up
     from public.categories c where c.is_active and c.id<>resolved;
 else
   select id,distance into resolved,best from
     (select s.id,sj_private.name_distance(key,sj_private.normalize_import_name(s.name)) distance
      from public.subtopics s where s.is_active and s.category_id=parent order by distance,s.id limit 1) ranked;
   select min(sj_private.name_distance(key,sj_private.normalize_import_name(s.name))) into runner_up
     from public.subtopics s where s.is_active and s.category_id=parent and s.id<>resolved;
 end if;
 if best<=allowance and (runner_up is null or best<runner_up) then return resolved; end if;
 return null;
end $$;
revoke all on function sj_private.normalize_import_name(text),
  sj_private.resolve_import_name(text,uuid) from public,anon,authenticated;
commit;
