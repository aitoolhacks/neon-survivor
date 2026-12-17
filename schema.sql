-- NEON SURVIVOR backend. Run once in Supabase > SQL Editor (safe to re-run).
-- Clients never touch tables directly: RLS is on with no policies, and all access
-- goes through SECURITY DEFINER functions that use auth.uid().

create table if not exists public.players(
  id uuid primary key,
  name text not null default 'Player',
  gems int not null default 0 check (gems >= 0),
  items text[] not null default '{}',
  badge text,
  login_day int not null default -9,
  login_streak int not null default 0,
  spin_day int not null default -9,
  progress jsonb not null default '{}',
  lifetime_runs int not null default 0,
  lifetime_kills bigint not null default 0,
  lifetime_best int not null default 0,
  created_at timestamptz not null default now()
);
alter table public.players add column if not exists name_set boolean not null default false;
create table if not exists public.runs(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.players(id) on delete cascade,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  time_s int, kills int, bosses int, level int, coins int, damage bigint, score int
);
create index if not exists runs_user_idx on public.runs(user_id, finished_at);
create index if not exists runs_finished_idx on public.runs(finished_at);
create table if not exists public.boss_claims(
  run_id uuid references public.runs(id) on delete cascade,
  idx int, gems int not null, user_id uuid not null, day int not null,
  primary key(run_id, idx)
);
create table if not exists public.spins(
  user_id uuid not null, day int not null, gems int not null, primary key(user_id, day)
);
create table if not exists public.challenge_claims(
  user_id uuid not null, day int not null, idx int not null, primary key(user_id, day, idx)
);
create table if not exists public.items(id text primary key, price int not null);
insert into public.items values
  ('world:inferno',400),('world:frozen',650),('world:jungle',900),('world:void',1300),('world:celestial',1800),
  ('skin:circuit',120),('skin:phantom',200),('skin:solar',350),('skin:glitch',400),('skin:seraph',900),('skin:dragon',1100)
on conflict (id) do update set price = excluded.price;
create table if not exists public.seasons(season date primary key, finalized_at timestamptz not null default now());
create table if not exists public.season_results(
  season date not null, user_id uuid not null, rank int not null, score int not null,
  time_s int not null, gems int not null, primary key(season, user_id)
);

alter table public.players enable row level security;
alter table public.runs enable row level security;
alter table public.boss_claims enable row level security;
alter table public.spins enable row level security;
alter table public.challenge_claims enable row level security;
alter table public.items enable row level security;
alter table public.seasons enable row level security;
alter table public.season_results enable row level security;

-- ---------- helpers (not callable by clients) ----------
create or replace function public.ns_today() returns int language sql stable as
$$ select ((now() at time zone 'utc')::date - date '1970-01-01')::int $$;

create or replace function public.ns_week() returns date language sql stable as
$$ select date_trunc('week', now() at time zone 'utc')::date $$;

-- Ensures the caller has a row and locks it for this transaction.
create or replace function public.ns_player() returns public.players
language plpgsql security definer set search_path = public as $$
declare p players;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  insert into players(id, name) values (auth.uid(), 'Player-' || left(auth.uid()::text, 4))
    on conflict (id) do nothing;
  select * into p from players where id = auth.uid() for update;
  return p;
end $$;

-- Today's best/total values from finished runs.
create or replace function public.ns_daily(u uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'kills', coalesce(sum(kills),0), 'coins', coalesce(sum(coins),0), 'damage', coalesce(sum(damage),0),
    'bosses', coalesce(sum(bosses),0), 'level', coalesce(max(level),0), 'time', coalesce(max(time_s),0))
  from runs where user_id = u and finished_at >= (date_trunc('day', now() at time zone 'utc') at time zone 'utc')
$$;

create or replace function public.ns_me() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'name', p.name, 'name_set', p.name_set, 'gems', p.gems, 'items', to_jsonb(p.items), 'progress', p.progress,
    'login', jsonb_build_object('day', p.login_day, 'streak', p.login_streak),
    'spin', jsonb_build_object('day', p.spin_day, 'history', coalesce(
      (select jsonb_agg(jsonb_build_object('day', s.day, 'gems', s.gems) order by s.day desc)
       from (select * from spins where user_id = p.id order by day desc limit 14) s), '[]'::jsonb)),
    'daily', jsonb_build_object('prog', ns_daily(p.id), 'claimed', coalesce(
      (select jsonb_agg(idx) from challenge_claims where user_id = p.id and day = ns_today()), '[]'::jsonb)))
  from players p where p.id = auth.uid()
$$;

-- Pays out every finished week exactly once. Called lazily; can also be scheduled with pg_cron.
create or replace function public.ns_finalize() returns void
language plpgsql security definer set search_path = public as $$
declare s date; r record; g int;
begin
  perform pg_advisory_xact_lock(778899);
  for s in
    select distinct date_trunc('week', finished_at at time zone 'utc')::date from runs
    where finished_at is not null and date_trunc('week', finished_at at time zone 'utc')::date < ns_week()
    except select season from seasons order by 1
  loop
    insert into seasons(season) values (s);
    update players set badge = null where badge is not null;
    for r in
      select user_id, score, time_s, row_number() over (order by score desc, finished_at, user_id)::int as rnk
      from (select distinct on (user_id) user_id, score, time_s, finished_at from runs
            where finished_at is not null and date_trunc('week', finished_at at time zone 'utc')::date = s
            order by user_id, score desc, finished_at) b
    loop
      g := case when r.rnk = 1 then 500 when r.rnk = 2 then 300 when r.rnk = 3 then 180
                when r.rnk <= 10 then 60 else 25 end;
      insert into season_results values (s, r.user_id, r.rnk, r.score, r.time_s, g);
      update players set gems = gems + g,
        badge = case r.rnk when 1 then '🥇' when 2 then '🥈' when 3 then '🥉' else badge end,
        items = case when r.rnk = 1 and not ('skin:champion' = any(items))
                     then array_append(items, 'skin:champion') else items end
      where id = r.user_id;
    end loop;
  end loop;
end $$;

-- ---------- client API ----------
create or replace function public.get_me() returns jsonb
language plpgsql security definer set search_path = public as $$
begin perform ns_finalize(); perform ns_player(); return ns_me(); end $$;

-- First name is free; every later change costs 50 Gems.
create or replace function public.set_name(p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p players := ns_player(); n text := btrim(regexp_replace(coalesce(p_name,''), '[^A-Za-z0-9 _.-]', '', 'g'));
begin
  if length(n) < 2 or length(n) > 16 then raise exception 'Name must be 2-16 letters or numbers'; end if;
  if p.name_set and p.name = n then return ns_me(); end if;
  if p.name_set and p.gems < 50 then raise exception 'You need 50 Gems to change your name'; end if;
  update players set name = n, name_set = true,
    gems = gems - (case when p.name_set then 50 else 0 end) where id = p.id;
  return ns_me();
end $$;

create or replace function public.save_progress(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform ns_player();
  if pg_column_size(p) > 8000 then raise exception 'Progress too large'; end if;
  update players set progress = p where id = auth.uid();
end $$;

create or replace function public.claim_login() returns jsonb
language plpgsql security definer set search_path = public as $$
declare p players := ns_player(); d int := ns_today(); n int;
begin
  if p.login_day >= d then raise exception 'Already claimed today'; end if;
  n := case when p.login_day = d - 1 then p.login_streak % 7 else 0 end;
  update players set login_day = d, login_streak = n + 1,
    gems = gems + (array[5,8,10,12,15,20,35])[n+1] where id = p.id;
  return ns_me();
end $$;

create or replace function public.do_spin() returns jsonb
language plpgsql security definer set search_path = public as $$
declare p players := ns_player(); d int := ns_today(); r double precision := random()*100; g int;
begin
  if p.spin_day >= d then raise exception 'Come back after the daily reset'; end if;
  g := case when r<28 then 2 when r<52 then 3 when r<72 then 5 when r<84 then 8
            when r<92 then 10 when r<97 then 15 when r<99 then 20 else 30 end;
  insert into spins values (p.id, d, g);
  update players set spin_day = d, gems = gems + g where id = p.id;
  return ns_me();
end $$;

create or replace function public.buy_item(p_item text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p players := ns_player(); c int;
begin
  if p_item = any(p.items) then return ns_me(); end if;
  select price into c from items where id = p_item;
  if c is null then raise exception 'Item is not for sale'; end if;
  if p.gems < c then raise exception 'Not enough Gems'; end if;
  update players set gems = gems - c, items = array_append(items, p_item) where id = p.id;
  return ns_me();
end $$;

create or replace function public.start_run() returns uuid
language plpgsql security definer set search_path = public as $$
declare p players := ns_player(); rid uuid;
begin
  delete from runs where user_id = p.id and finished_at is null and started_at < now() - interval '6 hours';
  if (select count(*) from runs where user_id = p.id and started_at > now() - interval '1 minute') >= 12 then
    raise exception 'Too many runs, wait a moment';
  end if;
  insert into runs(user_id) values (p.id) returning id into rid;
  return rid;
end $$;

-- One claim per (run, boss number); the boss cannot exist before idx*90 s of server time.
create or replace function public.claim_boss(p_run uuid, p_idx int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p players := ns_player(); r runs; g int; used int; d int := ns_today();
begin
  select * into r from runs where id = p_run and user_id = p.id for update;
  if r.id is null or r.finished_at is not null then raise exception 'Invalid run'; end if;
  if p_idx < 1 or extract(epoch from now() - r.started_at) < p_idx*90 then raise exception 'Invalid boss defeat'; end if;
  if exists(select 1 from boss_claims where run_id = p_run and idx = p_idx) then return ns_me(); end if;
  g := case when p_idx % 5 = 0 then 25 + floor(random()*16)
            when p_idx % 3 = 0 then 15 + floor(random()*11)
            else 5 + floor(random()*6) end;
  select coalesce(sum(gems),0) into used from boss_claims where user_id = p.id and day = d;
  g := greatest(0, least(g, 150 - used));
  insert into boss_claims values (p_run, p_idx, g, p.id, d);
  update players set gems = gems + g where id = p.id;
  return ns_me();
end $$;

-- The server computes the score and rejects impossible numbers.
create or replace function public.submit_run(p_run uuid, p_time int, p_kills int, p_bosses int,
  p_level int, p_coins int, p_damage bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p players := ns_player(); r runs; sc int; rk int;
begin
  select * into r from runs where id = p_run and user_id = p.id for update;
  if r.id is null then raise exception 'Unknown run'; end if;
  if r.finished_at is not null then raise exception 'Run already submitted'; end if;
  if p_time is null or p_kills is null or p_bosses is null or p_level is null or p_coins is null or p_damage is null
     or p_time < 0 or p_time > extract(epoch from now() - r.started_at) + 5 or p_time > 7200
     or p_kills < 0 or p_kills > p_time*12 + 30
     or p_bosses < 0 or p_bosses > p_time/90
     or p_level < 1 or p_level > 8 + p_time/4
     or p_coins < 0 or p_coins > p_time*8 + 100
     or p_damage < 0 or p_damage > p_time::bigint*5000 + 5000
  then raise exception 'Run rejected by validation'; end if;
  sc := p_time*10 + p_kills*5 + p_bosses*1000 + p_level*100;
  update runs set finished_at = now(), time_s = p_time, kills = p_kills, bosses = p_bosses,
    level = p_level, coins = p_coins, damage = p_damage, score = sc where id = p_run;
  update players set lifetime_runs = lifetime_runs + 1, lifetime_kills = lifetime_kills + p_kills,
    lifetime_best = greatest(lifetime_best, sc) where id = p.id;
  perform ns_finalize();
  select rnk into rk from (
    select user_id, row_number() over (order by max(score) desc, min(finished_at), user_id) as rnk
    from runs where finished_at is not null and date_trunc('week', finished_at at time zone 'utc')::date = ns_week()
    group by user_id) t where user_id = p.id;
  return jsonb_build_object('rank', rk, 'me', ns_me());
end $$;

create or replace function public.claim_challenge(p_idx int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p players := ns_player(); d int := ns_today(); m text; goal bigint; g int;
begin
  -- mirrors CH_POOL in index.html
  if p_idx = 0 then
    if (d+0)%2 = 0 then m:='kills'; goal:=150; g:=5; else m:='coins'; goal:=60; g:=6; end if;
  elsif p_idx = 1 then
    if (d+1)%2 = 0 then m:='level'; goal:=10; g:=8; else m:='damage'; goal:=15000; g:=10; end if;
  elsif p_idx = 2 then
    if (d+2)%2 = 0 then m:='time'; goal:=240; g:=12; else m:='bosses'; goal:=1; g:=15; end if;
  else raise exception 'Unknown challenge'; end if;
  if (ns_daily(p.id)->>m)::bigint < goal then raise exception 'Challenge not complete'; end if;
  insert into challenge_claims values (p.id, d, p_idx); -- primary key blocks a second claim
  update players set gems = gems + g where id = p.id;
  return ns_me();
end $$;

create or replace function public.leaderboard() returns jsonb
language plpgsql security definer set search_path = public as $$
declare weekly jsonb; alltime jsonb; hist jsonb; me uuid;
begin
  perform ns_finalize(); perform ns_player(); me := auth.uid();
  with best as (
    select distinct on (user_id) user_id, score, time_s, finished_at from runs
    where finished_at is not null and date_trunc('week', finished_at at time zone 'utc')::date = ns_week()
    order by user_id, score desc, finished_at),
  ranked as (select *, row_number() over (order by score desc, finished_at, user_id) as rnk from best)
  select coalesce(jsonb_agg(jsonb_build_object('rank', rnk, 'name', pl.name, 'badge', pl.badge,
           'score', score, 'time', time_s, 'me', user_id = me) order by rnk), '[]'::jsonb)
  into weekly from ranked join players pl on pl.id = user_id where rnk <= 50 or user_id = me;

  with ranked as (select *, row_number() over (order by lifetime_best desc, created_at, id) as rnk
                  from players where lifetime_runs > 0)
  select coalesce(jsonb_agg(jsonb_build_object('rank', rnk, 'name', name, 'badge', badge,
           'score', lifetime_best, 'me', id = me) order by rnk), '[]'::jsonb)
  into alltime from ranked where rnk <= 20 or id = me;

  select coalesce(jsonb_agg(jsonb_build_object('season', s.season, 'rows', (
    select coalesce(jsonb_agg(jsonb_build_object('rank', sr.rank, 'name', pl.name, 'score', sr.score,
             'time', sr.time_s, 'gems', sr.gems, 'me', sr.user_id = me) order by sr.rank), '[]'::jsonb)
    from season_results sr join players pl on pl.id = sr.user_id
    where sr.season = s.season and (sr.rank <= 3 or sr.user_id = me))) order by s.season desc), '[]'::jsonb)
  into hist from (select season from seasons order by season desc limit 8) s;

  return jsonb_build_object('weekly', weekly, 'alltime', alltime, 'history', hist, 'me', ns_me());
end $$;

-- ---------- permissions ----------
revoke all on all tables in schema public from anon, authenticated;
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p
           join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = any(array['ns_today','ns_week','ns_player','ns_daily','ns_me',
             'ns_finalize','get_me','set_name','save_progress','claim_login','do_spin','buy_item','start_run',
             'claim_boss','submit_run','claim_challenge','leaderboard'])
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname not like 'ns\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;
