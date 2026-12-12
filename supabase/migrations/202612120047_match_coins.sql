-- 1v1 coins replace the five-games-a-day limit from migration 044.
-- Every human has 100 coins per IST day. Each match takes 20 from both players
-- at the countdown. The winner gets their own 20 back and the loser does not;
-- a draw or an abandoned match returns 20 to each. Nobody ever goes above 100.
-- The 044 function names are kept, so matchmaking needs no rewrite and the app
-- builds already installed keep working.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';
-- No match may start or finish halfway through the switch.
lock table public.matches in share row exclusive mode;

-- A missing row means the player has not staked today and still has 100.
create table sj_private.coin_wallets (
 user_id uuid not null references public.profiles(id) on delete cascade,
 coin_day date not null,
 balance int not null check(balance>=0),
 primary key(user_id,coin_day)
);
alter table sj_private.coin_wallets enable row level security;
revoke all on sj_private.coin_wallets from public,anon,authenticated,service_role;

-- One row per match and human. payout stays null until the match ends.
-- No cascading match key: removing game history cannot move coins.
create table sj_private.coin_stakes (
 match_id uuid not null,
 user_id uuid not null references public.profiles(id) on delete cascade,
 coin_day date not null,
 staked_at timestamptz not null,
 payout smallint check(payout in (0,20)),
 primary key(match_id,user_id)
);
create index coin_stakes_player on sj_private.coin_stakes(user_id);
alter table sj_private.coin_stakes enable row level security;
revoke all on sj_private.coin_stakes from public,anon,authenticated,service_role;

create function sj_private.coin_balance(player uuid,at_time timestamptz default clock_timestamp()) returns int
language sql stable security definer set search_path='' as $$
 select coalesce((select balance from sj_private.coin_wallets
 where user_id=player and coin_day=sj_private.match_day(at_time)),100)
$$;

-- How many more matches the balance pays for. Matchmaking refuses at zero.
create or replace function sj_private.remaining_match_chances(player uuid,at_time timestamptz default clock_timestamp()) returns int
language sql stable security definer set search_path='' as $$
 select sj_private.coin_balance(player,at_time)/20
$$;

create or replace function sj_private.consume_match_chances(mid uuid) returns void
language plpgsql security definer set search_path='' as $$
declare actor record; staked timestamptz; day date;
begin
 -- One ordered lock per human makes check+stake atomic across devices/requests.
 for actor in select p.id from public.profiles p join public.matches m
   on p.id in(m.player1_id,m.player2_id) where m.id=mid and not p.is_bot order by p.id loop
  perform pg_advisory_xact_lock(hashtext('sj_daily_1v1_'||actor.id::text));
 end loop;
 -- Sample after waiting for locks: a transaction waiting across midnight uses
 -- the new IST day, rather than the transaction's stale now() timestamp.
 staked=clock_timestamp(); day=sj_private.match_day(staked);
 for actor in select p.id from public.profiles p join public.matches m
   on p.id in(m.player1_id,m.player2_id) where m.id=mid and not p.is_bot order by p.id loop
  if exists(select 1 from sj_private.coin_stakes where match_id=mid and user_id=actor.id) then continue; end if;
  insert into sj_private.coin_wallets(user_id,coin_day,balance) values(actor.id,day,100)
  on conflict(user_id,coin_day) do nothing;
  update sj_private.coin_wallets set balance=balance-20
  where user_id=actor.id and coin_day=day and balance>=20;
  if not found then raise exception 'DAILY_MATCH_LIMIT_REACHED'; end if;
  insert into sj_private.coin_stakes(match_id,user_id,coin_day,staked_at) values(mid,actor.id,day,staked);
  perform realtime.send(jsonb_build_object('table','daily_match_chances'),'changed','data:user:'||actor.id::text,true);
 end loop;
end $$;

-- Pays out whichever way a match ends (finish, forfeit, abandon, deletion).
-- The stake's own day is credited, so a match that runs past midnight never
-- changes the new day's 100.
create function sj_private.settle_match_coins() returns trigger
language plpgsql security definer set search_path='' as $$
declare stake record; pay int;
begin
 for stake in select user_id,coin_day from sj_private.coin_stakes
   where match_id=new.id and payout is null order by user_id for update loop
  -- Only a loser forfeits the stake; nobody gains coins.
  pay=case when new.status='abandoned' or new.winner_id is null
             or new.winner_id=stake.user_id then 20 else 0 end;
  update sj_private.coin_stakes set payout=pay where match_id=new.id and user_id=stake.user_id;
  update sj_private.coin_wallets set balance=balance+pay
  where user_id=stake.user_id and coin_day=stake.coin_day;
  perform realtime.send(jsonb_build_object('table','daily_match_chances'),'changed','data:user:'||stake.user_id::text,true);
 end loop;
 return null;
end $$;
create trigger settle_match_coins after update of status on public.matches
for each row when(old.status in ('pending','in_progress') and new.status in ('completed','abandoned'))
execute function sj_private.settle_match_coins();

create or replace function public.get_daily_match_chances() returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); instant timestamptz=clock_timestamp(); day date; coins int; games int;
begin
 day=sj_private.match_day(instant);
 coins=sj_private.coin_balance(uid,instant);
 -- limit/used/remaining serve app builds that still show five hearts.
 games=least(5,coins/20);
 return jsonb_build_object('coins',coins,'entry_fee',20,'limit',5,'used',5-games,'remaining',games,'day',day,
  'server_now',instant,'resets_at',(day+1)::timestamp at time zone 'Asia/Kolkata');
end $$;

revoke all on function sj_private.coin_balance(uuid,timestamptz),sj_private.settle_match_coins()
 from public,anon,authenticated,service_role;

commit;
