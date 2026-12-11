-- Video lessons: YouTube links filed under the existing subjects and topics.
-- Only the link and title are stored; the video itself stays on YouTube.
-- Signed-in users read; editors add and remove through guarded functions.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';

create table public.videos (
 id uuid primary key default gen_random_uuid(),
 category_id uuid not null references public.categories(id),
 subtopic_id uuid not null,
 youtube_id text not null check(youtube_id ~ '^[A-Za-z0-9_-]{11}$'),
 title text not null check(length(trim(title)) between 1 and 150),
 created_by uuid references public.profiles(id) on delete set null,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(subtopic_id,category_id) references public.subtopics(id,category_id),
 unique(subtopic_id,youtube_id)
);
-- One topic's page of lessons, oldest first, is the only list query.
create index videos_topic_order on public.videos(subtopic_id,created_at,id);

alter table public.videos enable row level security;
revoke all on public.videos from public,anon,authenticated;
create policy visible_videos on public.videos for select to authenticated using(true);
grant select(id,category_id,subtopic_id,youtube_id,title,created_at) on public.videos to authenticated;
create trigger touch_updated before update on public.videos
 for each row execute function sj_private.touch_updated_at();

-- One grouped query feeds both the subject and the topic screens.
create function public.get_video_counts()
returns table(category_id uuid, subtopic_id uuid, videos int)
language sql stable security invoker set search_path='' as $$
 select v.category_id, v.subtopic_id, count(*)::int from public.videos v group by v.category_id, v.subtopic_id
$$;

create function public.admin_add_video(topic_id uuid, video_id text, video_title text) returns uuid
language plpgsql security definer set search_path='' as $$
declare subject uuid; added uuid;
begin
 perform sj_private.require_admin('editor');
 select s.category_id into subject from public.subtopics s join public.categories c on c.id=s.category_id
 where s.id=topic_id and s.is_active and c.is_active;
 if subject is null then raise exception 'TOPIC_UNAVAILABLE'; end if;
 if video_id is null or video_id !~ '^[A-Za-z0-9_-]{11}$' then raise exception 'INVALID_VIDEO'; end if;
 if video_title is null or length(trim(video_title)) not between 1 and 150 then raise exception 'INVALID_TITLE'; end if;
 insert into public.videos(category_id,subtopic_id,youtube_id,title,created_by)
 values(subject,topic_id,video_id,trim(video_title),auth.uid())
 on conflict(subtopic_id,youtube_id) do nothing
 returning id into added;
 if added is null then raise exception 'VIDEO_ALREADY_ADDED'; end if;
 perform sj_private.audit('add','videos',added::text,
  jsonb_build_object('youtube_id',video_id,'subtopic_id',topic_id,'title',trim(video_title)));
 return added;
end $$;

create function public.admin_remove_video(video uuid) returns void
language plpgsql security definer set search_path='' as $$
declare removed jsonb;
begin
 perform sj_private.require_admin('editor');
 delete from public.videos v where v.id=video returning to_jsonb(v) into removed;
 if removed is null then raise exception 'VIDEO_NOT_FOUND'; end if;
 perform sj_private.audit('remove','videos',video::text,removed);
end $$;

revoke all on function public.get_video_counts(),public.admin_add_video(uuid,text,text),public.admin_remove_video(uuid) from public,anon,authenticated;
grant execute on function public.get_video_counts(),public.admin_add_video(uuid,text,text),public.admin_remove_video(uuid) to authenticated;
commit;
