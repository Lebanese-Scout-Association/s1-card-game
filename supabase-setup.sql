-- Ace of Leaders: accounts, saved booklets, pack limits, one-time codes and the admin dashboard.
-- Run the whole file in the Supabase SQL Editor. It is safe to run again: it keeps all accounts and booklets.
--
-- The game never reads the tables directly. It only calls the functions below, so usernames,
-- password hashes and other people's data stay private. Passwords are stored as bcrypt hashes.
--
-- The admin password is NOT in this file (the file is public). Set it once, in the SQL Editor only:
--     select public.s1_admin_set_password('your password here');

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------- tables

create table if not exists public.s1_accounts (
  id           uuid primary key default gen_random_uuid(),
  username     text not null,
  username_key text not null unique,          -- lower-case copy: "Ali" and "ali" are the same account
  pass_hash    text not null,
  state        jsonb not null default '{}'::jsonb,  -- the booklet: {"owned": {"<card id>": copies}, "total": packs opened}
  bonus        int  not null default 0,       -- extra packs on top of the 100 everyone starts with
  failed       int  not null default 0,       -- wrong passwords in a row
  locked_until timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table if not exists public.s1_sessions (
  token_hash text primary key,                -- sha-256 of the login token kept in the browser
  account_id uuid not null references public.s1_accounts(id) on delete cascade,
  expires_at timestamptz not null default now() + interval '90 days'
);

-- The cards and their rarity, rarest first: 1 icon, 2 legendary, 3 ones to watch, 4 epic, 5 rare, 6 common.
-- Must match the CARDS list in index.html.
create table if not exists public.s1_cards (
  id int primary key,
  r  smallint not null check (r between 1 and 6)
);
-- Upgrade: older databases only allowed 1-3, then 1-4 (before the icon and ones-to-watch levels).
alter table public.s1_cards drop constraint if exists s1_cards_r_check;
alter table public.s1_cards add constraint s1_cards_r_check check (r between 1 and 6);

-- One-time codes. Each adds packs to the first account that uses it.
create table if not exists public.s1_codes (
  code         text primary key,
  packs        int not null default 6,
  created_at   timestamptz not null default now(),
  used_by      uuid references public.s1_accounts(id) on delete set null,
  used_by_name text,
  used_at      timestamptz
);

-- Players asking the admin for more packs.
create table if not exists public.s1_requests (
  id         bigint generated always as identity primary key,
  account_id uuid not null references public.s1_accounts(id) on delete cascade,
  status     text not null default 'pending' check (status in ('pending', 'granted', 'declined')),
  created_at timestamptz not null default now(),
  decided_at timestamptz
);
create unique index if not exists s1_requests_one_pending on public.s1_requests (account_id) where status = 'pending';

-- The single admin login.
create table if not exists public.s1_admin (
  id           boolean primary key default true check (id),
  pass_hash    text not null,
  failed       int not null default 0,
  locked_until timestamptz
);
create table if not exists public.s1_admin_sessions (
  token_hash text primary key,
  expires_at timestamptz not null default now() + interval '12 hours'
);

-- Row level security on, with no policies: nobody can touch the tables through the API.
alter table public.s1_accounts       enable row level security;
alter table public.s1_sessions       enable row level security;
alter table public.s1_cards          enable row level security;
alter table public.s1_codes          enable row level security;
alter table public.s1_requests       enable row level security;
alter table public.s1_admin          enable row level security;
alter table public.s1_admin_sessions enable row level security;
revoke all on public.s1_accounts, public.s1_sessions, public.s1_cards, public.s1_codes,
              public.s1_requests, public.s1_admin, public.s1_admin_sessions from anon, authenticated;

-- ---------------------------------------------------------------- helpers (not callable from the game)

-- A json number as a safe whole number (anything else counts as 0).
create or replace function public.s1_int(x jsonb)
returns int language sql immutable as $$
  select case when jsonb_typeof(x) = 'number'
              then least(greatest(x::text::numeric, 0), 1000000000)::int else 0 end;
$$;

-- Upgrade from the first version: add the bonus column. Players who already opened packs keep
-- their cards and start with a fresh 5 packs from now on.
do $$
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 's1_accounts' and column_name = 'bonus') then
    alter table public.s1_accounts add column bonus int not null default 0;
    update public.s1_accounts set bonus = public.s1_int(state -> 'total') where true;
  end if;
end $$;

insert into public.s1_cards (id, r)
-- 2026-12-22: Kayed El Miari (22) and Karim El Yaman (23) legendary; the rest of the South District council (24-37)
-- and Ibrahim Antar (16) epic; unit leaders rare; all assistants common.
-- 2026-12-23: the LSA General Commission (67-85): the General Commissioner (67) and her deputy (68) legendary,
-- the commissioners epic, the assistant commissioners rare.
-- 2026-12-23: Icons: Mohamad Ghaddar (86), who started LSA in Saida, legendary.
-- 2026-12-24: Icons: Hadi Hamoud (87), group leader 2000 till 2005, legendary.
-- 2026-12-24: Icons: Linor Hariri (88), Cubs Golden Star 2015, legendary.
-- 2026-12-24: Ones to Watch: Saad Bitar (89), Rovers First Band Leader 2025, legendary.
-- 2026-12-24: Ones to Watch: Salma Merhi (90), Rambler's Badge, legendary.
-- 2026-12-24 (Ahmad): six rarities. Icon: the Icons (86-88). Legendary: the whole General Commission (67-85).
-- Ones to Watch: 89-90. Epic: the whole South District council (22-37), Ibrahim Antar (16) and Tala Ayoub (51).
-- Rare: the unit leaders of Saida 1, 5 and 6. Common: their assistants.
-- 2026-12-24: Icons: Tamer Ghaddar (91), S1 and SD alumni, icon.
select id, case when id in (86, 87, 88, 91) then 1
                when id between 67 and 85 then 2
                when id in (89, 90) then 3
                when id between 22 and 37 or id in (16, 51) then 4
                when id in (1, 3, 9, 10, 17, 18, 21, 38, 40, 42, 46, 48, 52, 55, 58, 62, 63, 65, 66) then 5
                else 6 end
from generate_series(1, 91) as id
on conflict (id) do update set r = excluded.r;

create or replace function public.s1_hash(p text)
returns text language sql immutable set search_path = public, extensions as $$
  select encode(digest(coalesce(p, ''), 'sha256'), 'hex');
$$;

create or replace function public.s1_account_by_token(p_token text)
returns uuid language sql stable security definer set search_path = public, extensions as $$
  select account_id from s1_sessions where token_hash = s1_hash(p_token) and expires_at > now();
$$;

-- What the game is told about an account: booklet, pack limit, and whether a request is waiting.
create or replace function public.s1_account_json(a public.s1_accounts)
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'ok', true,
    'username', a.username,
    'state', a.state,
    'limit', 100 + a.bonus,
    'pending', exists (select 1 from s1_requests q where q.account_id = a.id and q.status = 'pending'));
$$;

create or replace function public.s1_admin_ok(p_admin text)
returns boolean language sql stable security definer set search_path = public, extensions as $$
  select exists (select 1 from s1_admin_sessions where token_hash = s1_hash(p_admin) and expires_at > now());
$$;

-- Set (or change) the admin password. Only runs from the SQL Editor.
create or replace function public.s1_admin_set_password(p_password text)
returns text language plpgsql security definer set search_path = public, extensions as $$
begin
  if char_length(coalesce(p_password, '')) < 6 then
    return 'Password too short: use at least 6 characters.';
  end if;
  insert into s1_admin (id, pass_hash) values (true, crypt(p_password, gen_salt('bf', 10)))
  on conflict (id) do update set pass_hash = excluded.pass_hash, failed = 0, locked_until = null;
  delete from s1_admin_sessions where true;
  return 'Admin password set.';
end $$;

-- ---------------------------------------------------------------- accounts

create or replace function public.s1_signup(p_username text, p_password text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_name  text := btrim(coalesce(p_username, ''));
  a       s1_accounts%rowtype;
  v_token text;
begin
  if char_length(v_name) < 3 or char_length(v_name) > 20 or v_name ~ '\s' then
    return json_build_object('ok', false, 'error', 'BAD_USERNAME');
  end if;
  if char_length(coalesce(p_password, '')) < 6 or octet_length(p_password) > 72 then
    return json_build_object('ok', false, 'error', 'BAD_PASSWORD');
  end if;
  begin
    insert into s1_accounts (username, username_key, pass_hash, state)
    values (v_name, lower(v_name), crypt(p_password, gen_salt('bf', 10)), '{"owned":{},"total":0}'::jsonb)
    returning * into a;
  exception when unique_violation then
    return json_build_object('ok', false, 'error', 'USERNAME_TAKEN');
  end;
  v_token := encode(gen_random_bytes(32), 'hex');
  insert into s1_sessions (token_hash, account_id) values (s1_hash(v_token), a.id);
  return (s1_account_json(a) || jsonb_build_object('token', v_token))::json;
end $$;

-- Log in. Eight wrong passwords in a row lock the account for 5 minutes.
create or replace function public.s1_login(p_username text, p_password text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a       s1_accounts%rowtype;
  v_token text;
begin
  select * into a from s1_accounts
  where username_key = lower(btrim(coalesce(p_username, ''))) for update;
  if not found then
    perform crypt(coalesce(p_password, ''), gen_salt('bf', 10));  -- same effort as a real check
    return json_build_object('ok', false, 'error', 'BAD_LOGIN');
  end if;
  if a.locked_until is not null and a.locked_until > now() then
    return json_build_object('ok', false, 'error', 'LOCKED');
  end if;
  if a.pass_hash <> crypt(coalesce(p_password, ''), a.pass_hash) then
    update s1_accounts set
      failed       = case when failed + 1 >= 8 then 0 else failed + 1 end,
      locked_until = case when failed + 1 >= 8 then now() + interval '5 minutes' else null end
    where id = a.id;
    return json_build_object('ok', false, 'error', 'BAD_LOGIN');
  end if;
  update s1_accounts set failed = 0, locked_until = null where id = a.id;
  delete from s1_sessions where account_id = a.id and expires_at < now();
  v_token := encode(gen_random_bytes(32), 'hex');
  insert into s1_sessions (token_hash, account_id) values (s1_hash(v_token), a.id);
  return (s1_account_json(a) || jsonb_build_object('token', v_token))::json;
end $$;

-- Coming back to the game: check the saved login token and load the booklet.
create or replace function public.s1_session(p_token text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a s1_accounts%rowtype;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token);
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  return s1_account_json(a)::json;
end $$;

create or replace function public.s1_logout(p_token text)
returns json language plpgsql security definer set search_path = public, extensions as $$
begin
  delete from s1_sessions where token_hash = s1_hash(p_token);
  return json_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- playing

-- Open one pack. The database checks the limit and draws the card, so neither can be faked.
-- Odds per card: icon 1, legendary 2, ones to watch 3, epic 4, rare 5, common 6 (the same weights the game shows).
create or replace function public.s1_open(p_token text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a       s1_accounts%rowtype;
  v_total int;
  v_card  int;
  v_owned jsonb;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token) for update;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  v_total := s1_int(a.state -> 'total');
  if v_total >= 100 + a.bonus then
    return (s1_account_json(a) || jsonb_build_object('ok', false, 'error', 'NO_PACKS'))::json;
  end if;
  -- the smallest key wins, and a card wins in proportion to the number it is divided by: its weight, r
  select c.id into v_card from s1_cards c order by -ln(1.0 - random()) / c.r limit 1;
  v_owned := case when jsonb_typeof(a.state -> 'owned') = 'object' then a.state -> 'owned' else '{}'::jsonb end;
  v_owned := v_owned || jsonb_build_object(v_card::text, s1_int(v_owned -> v_card::text) + 1);
  update s1_accounts
  set state = jsonb_build_object('owned', v_owned, 'total', v_total + 1), updated_at = now()
  where id = a.id returning * into a;
  return (s1_account_json(a) || jsonb_build_object('card', v_card))::json;
end $$;

-- Start a new booklet: the cards go, but the packs already opened still count against the limit.
create or replace function public.s1_reset(p_token text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a s1_accounts%rowtype;
begin
  update s1_accounts
  set state = jsonb_build_object('owned', '{}'::jsonb, 'total', s1_int(state -> 'total')), updated_at = now()
  where id = s1_account_by_token(p_token) returning * into a;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  return s1_account_json(a)::json;
end $$;

-- Use a one-time code. Works once, for one account.
create or replace function public.s1_redeem(p_token text, p_code text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a       s1_accounts%rowtype;
  v_code  text := regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g');
  v_packs int;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token) for update;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  update s1_codes set used_by = a.id, used_by_name = a.username, used_at = now()
  where code = v_code and used_at is null returning packs into v_packs;
  if not found then
    return json_build_object('ok', false, 'error',
      case when exists (select 1 from s1_codes where code = v_code) then 'CODE_USED' else 'BAD_CODE' end);
  end if;
  update s1_accounts set bonus = bonus + v_packs where id = a.id returning * into a;
  return (s1_account_json(a) || jsonb_build_object('added', v_packs))::json;
end $$;

-- Ask the admin for more packs (one request at a time).
create or replace function public.s1_request(p_token text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a s1_accounts%rowtype;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token);
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  insert into s1_requests (account_id) values (a.id) on conflict do nothing;
  return s1_account_json(a)::json;
end $$;

-- Leaderboard: every player who owns at least one card, with their username, owned cards and pack count.
create or replace function public.s1_leaderboard()
returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(r), '[]'::json) from (
    select a.username, a.state -> 'owned' as owned, s1_int(a.state -> 'total') as total, a.updated_at
    from s1_accounts a
    where jsonb_typeof(a.state -> 'owned') = 'object' and a.state -> 'owned' <> '{}'::jsonb
    order by a.updated_at desc
    limit 500
  ) r;
$$;

-- ---------------------------------------------------------------- admin

-- Admin login. Five wrong passwords in a row lock the dashboard for 5 minutes.
create or replace function public.s1_admin_login(p_password text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  ad      s1_admin%rowtype;
  v_token text;
begin
  select * into ad from s1_admin where id for update;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_ADMIN');
  end if;
  if ad.locked_until is not null and ad.locked_until > now() then
    return json_build_object('ok', false, 'error', 'LOCKED');
  end if;
  if ad.pass_hash <> crypt(coalesce(p_password, ''), ad.pass_hash) then
    update s1_admin set
      failed       = case when failed + 1 >= 5 then 0 else failed + 1 end,
      locked_until = case when failed + 1 >= 5 then now() + interval '5 minutes' else null end
    where id;
    return json_build_object('ok', false, 'error', 'BAD_LOGIN');
  end if;
  update s1_admin set failed = 0, locked_until = null where id;
  delete from s1_admin_sessions where expires_at < now();
  v_token := encode(gen_random_bytes(32), 'hex');
  insert into s1_admin_sessions (token_hash) values (s1_hash(v_token));
  return json_build_object('ok', true, 'token', v_token);
end $$;

create or replace function public.s1_admin_logout(p_admin text)
returns json language plpgsql security definer set search_path = public, extensions as $$
begin
  delete from s1_admin_sessions where token_hash = s1_hash(p_admin);
  return json_build_object('ok', true);
end $$;

-- Everything the dashboard shows: totals, players, waiting requests and codes.
create or replace function public.s1_admin_dashboard(p_admin text)
returns json language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_cards int;
  v_out   json;
begin
  if not s1_admin_ok(p_admin) then
    return json_build_object('ok', false, 'error', 'NO_ADMIN_SESSION');
  end if;
  select count(*) into v_cards from s1_cards;
  with p as (
    select a.id, a.username, s1_int(a.state -> 'total') as used, 100 + a.bonus as lim, a.bonus,
           (select count(*) from jsonb_each(case when jsonb_typeof(a.state -> 'owned') = 'object'
                                                 then a.state -> 'owned' else '{}'::jsonb end))::int as cards,
           a.created_at, a.updated_at
    from s1_accounts a
  )
  select json_build_object(
    'ok', true,
    'stats', json_build_object(
      'players',       (select count(*) from p),
      'active7',       (select count(*) from p where updated_at > now() - interval '7 days' and used > 0),
      'packs_opened',  (select coalesce(sum(used), 0) from p),
      'packs_left',    (select coalesce(sum(greatest(lim - used, 0)), 0) from p),
      'packs_granted', (select coalesce(sum(bonus), 0) from p),
      'full_booklets', (select count(*) from p where cards >= v_cards),
      'card_count',    v_cards,
      'codes_unused',  (select count(*) from s1_codes where used_at is null),
      'codes_used',    (select count(*) from s1_codes where used_at is not null),
      'pending',       (select count(*) from s1_requests where status = 'pending')),
    'players', (select coalesce(json_agg(json_build_object(
                  'username', username, 'used', used, 'limit', lim, 'left', greatest(lim - used, 0),
                  'cards', cards, 'created_at', created_at, 'updated_at', updated_at)
                  order by used desc, username), '[]'::json) from p),
    'requests', (select coalesce(json_agg(json_build_object(
                  'id', q.id, 'username', p.username, 'created_at', q.created_at,
                  'used', p.used, 'limit', p.lim) order by q.created_at), '[]'::json)
                 from s1_requests q join p on p.id = q.account_id where q.status = 'pending'),
    'codes', (select coalesce(json_agg(c order by c.used_at is not null, c.created_at desc), '[]'::json)
              from (select code, packs, created_at, used_by_name, used_at
                    from s1_codes order by used_at is not null, created_at desc limit 300) c)
  ) into v_out;
  return v_out;
end $$;

-- Make new one-time codes (10 characters, no look-alike letters).
create or replace function public.s1_admin_new_codes(p_admin text, p_count int, p_packs int)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_alpha text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_bytes bytea;
  v_code  text;
  v_codes text[] := '{}';
  v_n     int := least(greatest(coalesce(p_count, 1), 1), 50);
  v_packs int := least(greatest(coalesce(p_packs, 6), 1), 100);
begin
  if not s1_admin_ok(p_admin) then
    return json_build_object('ok', false, 'error', 'NO_ADMIN_SESSION');
  end if;
  while coalesce(array_length(v_codes, 1), 0) < v_n loop
    v_bytes := gen_random_bytes(10);
    v_code := '';
    for i in 0..9 loop
      v_code := v_code || substr(v_alpha, get_byte(v_bytes, i) % 32 + 1, 1);
    end loop;
    begin
      insert into s1_codes (code, packs) values (v_code, v_packs);
      v_codes := v_codes || v_code;
    exception when unique_violation then null;
    end;
  end loop;
  return json_build_object('ok', true, 'codes', v_codes, 'packs', v_packs);
end $$;

-- Delete a code that has not been used yet (for example one sent to the wrong person).
create or replace function public.s1_admin_delete_code(p_admin text, p_code text)
returns json language plpgsql security definer set search_path = public, extensions as $$
begin
  if not s1_admin_ok(p_admin) then
    return json_build_object('ok', false, 'error', 'NO_ADMIN_SESSION');
  end if;
  delete from s1_codes where code = p_code and used_at is null;
  return json_build_object('ok', found);
end $$;

-- Give a player extra packs directly (a negative number takes extra packs away; the 100 starting packs stay).
-- "applied" in the answer is the change that was really made.
create or replace function public.s1_admin_grant(p_admin text, p_username text, p_packs int)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id  uuid;
  v_old int;
  v_new int;
begin
  if not s1_admin_ok(p_admin) then
    return json_build_object('ok', false, 'error', 'NO_ADMIN_SESSION');
  end if;
  if p_packs is null or p_packs = 0 or abs(p_packs) > 1000 then
    return json_build_object('ok', false, 'error', 'BAD_PACKS');
  end if;
  select id, bonus into v_id, v_old from s1_accounts
  where username_key = lower(btrim(coalesce(p_username, ''))) for update;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_PLAYER');
  end if;
  v_new := greatest(v_old + p_packs, 0);
  update s1_accounts set bonus = v_new where id = v_id;
  return json_build_object('ok', true, 'applied', v_new - v_old);
end $$;

-- Answer a request: grant it (adds packs) or decline it.
create or replace function public.s1_admin_decide(p_admin text, p_request bigint, p_grant boolean, p_packs int)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_account uuid;
  v_packs   int := least(greatest(coalesce(p_packs, 6), 1), 1000);
begin
  if not s1_admin_ok(p_admin) then
    return json_build_object('ok', false, 'error', 'NO_ADMIN_SESSION');
  end if;
  update s1_requests set status = case when p_grant then 'granted' else 'declined' end, decided_at = now()
  where id = p_request and status = 'pending' returning account_id into v_account;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_REQUEST');
  end if;
  if p_grant then
    update s1_accounts set bonus = bonus + v_packs where id = v_account;
  end if;
  return json_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- permissions

-- The old "save whatever the browser sends" function is gone: packs are opened by s1_open now.
drop function if exists public.s1_save(text, jsonb);

-- ---------------------------------------------------------------- group chat

-- One room for every player. It starts empty each day at midnight, Beirut time.
create table if not exists public.s1_chat (
  id         bigint generated always as identity primary key,
  account_id uuid not null references public.s1_accounts(id) on delete cascade,
  username   text not null,
  body       text not null check (char_length(body) between 1 and 300),
  created_at timestamptz not null default now()
);
create index if not exists s1_chat_created on public.s1_chat (created_at);
-- A message can answer an earlier one.
alter table public.s1_chat add column if not exists reply_to bigint references public.s1_chat(id) on delete set null;

-- One reaction per player per message: like, love, laugh or fire.
create table if not exists public.s1_chat_react (
  message_id bigint not null references public.s1_chat(id) on delete cascade,
  account_id uuid   not null references public.s1_accounts(id) on delete cascade,
  emoji      text   not null check (emoji in ('like', 'love', 'laugh', 'fire')),
  primary key (message_id, account_id)
);

-- When each player last had the chat open: this is how "online" is counted.
create table if not exists public.s1_chat_seen (
  account_id uuid primary key references public.s1_accounts(id) on delete cascade,
  seen_at    timestamptz not null default now()
);

alter table public.s1_chat       enable row level security;
alter table public.s1_chat_react enable row level security;
alter table public.s1_chat_seen  enable row level security;
revoke all on public.s1_chat, public.s1_chat_react, public.s1_chat_seen from anon, authenticated;

-- When today's chat began: the last midnight in Beirut.
create or replace function public.s1_chat_day()
returns timestamptz language sql stable as $$
  select date_trunc('day', now() at time zone 'Asia/Beirut') at time zone 'Asia/Beirut';
$$;

-- Today's messages after message number p_after (0 for all of them), oldest first, 200 at most,
-- with every reaction on today's messages and how many players have the chat open.
-- The game calls this every few seconds while the chat is open, which is also what marks a player as online.
create or replace function public.s1_chat_list(p_token text, p_after bigint)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id  uuid := s1_account_by_token(p_token);
  v_day timestamptz := s1_chat_day();
begin
  if v_id is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  insert into s1_chat_seen (account_id, seen_at) values (v_id, now())
    on conflict (account_id) do update set seen_at = now();
  return json_build_object(
    'ok', true,
    'day', to_char(now() at time zone 'Asia/Beirut', 'YYYY-MM-DD'),
    'online', (select count(*) from s1_chat_seen where seen_at > now() - interval '25 seconds'),
    'who', coalesce((
      select json_agg(w.username order by (w.id = v_id) desc, lower(w.username)) from (
        select a.id, a.username from s1_chat_seen s join s1_accounts a on a.id = s.account_id
        where s.seen_at > now() - interval '25 seconds'
        order by s.seen_at desc limit 100
      ) w), '[]'::json),
    'messages', coalesce((
      select json_agg(m order by m.id) from (
        select c.id, c.username as u, c.body as t, c.created_at as at, (c.account_id = v_id) as me,
               case when p.id is not null then json_build_object('u', p.username, 't', left(p.body, 90)) end as r
        from s1_chat c
        left join s1_chat p on p.id = c.reply_to and p.created_at >= v_day
        where c.created_at >= v_day and c.id > coalesce(p_after, 0)
        order by c.id desc limit 200) m), '[]'::json),
    'reacts', coalesce((
      select json_agg(x) from (
        select r.message_id as id, r.emoji as e, count(*) as n, bool_or(r.account_id = v_id) as me
        from s1_chat_react r
        join s1_chat c on c.id = r.message_id
        where c.created_at >= v_day
        group by r.message_id, r.emoji) x), '[]'::json));
end $$;

-- Send a message: 300 characters at most, one every 2 seconds and 15 a minute per player.
-- p_reply is the number of the message being answered, if any.
-- Sending also throws away the messages of earlier days.
drop function if exists public.s1_chat_send(text, text);
create or replace function public.s1_chat_send(p_token text, p_text text, p_reply bigint default null)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a       s1_accounts%rowtype;
  v_text  text := btrim(regexp_replace(coalesce(p_text, ''), '\s+', ' ', 'g'));
  v_reply bigint;
  v_id    bigint;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token);
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  if v_text = '' then
    return json_build_object('ok', false, 'error', 'EMPTY');
  end if;
  if char_length(v_text) > 300 then
    return json_build_object('ok', false, 'error', 'TOO_LONG');
  end if;
  delete from s1_chat where created_at < s1_chat_day();
  if exists (select 1 from s1_chat where account_id = a.id and created_at > now() - interval '2 seconds')
     or (select count(*) from s1_chat where account_id = a.id and created_at > now() - interval '1 minute') >= 15 then
    return json_build_object('ok', false, 'error', 'SLOW_DOWN');
  end if;
  select c.id into v_reply from s1_chat c where c.id = p_reply;   -- a reply to a message that is gone is sent as a plain message
  insert into s1_chat (account_id, username, body, reply_to) values (a.id, a.username, v_text, v_reply) returning id into v_id;
  return json_build_object('ok', true, 'id', v_id);
end $$;

-- React to a message. The same reaction again takes it back; a different one replaces it.
create or replace function public.s1_chat_react(p_token text, p_id bigint, p_emoji text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id  uuid := s1_account_by_token(p_token);
  v_old text;
begin
  if v_id is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  if p_emoji is null or p_emoji not in ('like', 'love', 'laugh', 'fire') then
    return json_build_object('ok', false, 'error', 'BAD_REACTION');
  end if;
  if not exists (select 1 from s1_chat where id = p_id and created_at >= s1_chat_day()) then
    return json_build_object('ok', false, 'error', 'GONE');
  end if;
  select emoji into v_old from s1_chat_react where message_id = p_id and account_id = v_id;
  if v_old = p_emoji then
    delete from s1_chat_react where message_id = p_id and account_id = v_id;
  else
    insert into s1_chat_react (message_id, account_id, emoji) values (p_id, v_id, p_emoji)
      on conflict (message_id, account_id) do update set emoji = excluded.emoji;
  end if;
  return json_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- trading

-- Offers between players: one card for one card, both of the same rarity.
-- An offer waits 7 days at most. Cards only move when the other player accepts.
create table if not exists public.s1_trades (
  id         bigint generated always as identity primary key,
  from_id    uuid not null references public.s1_accounts(id) on delete cascade,
  to_id      uuid not null references public.s1_accounts(id) on delete cascade,
  give_card  int  not null,                   -- what the player who made the offer gives
  get_card   int  not null,                   -- what they want back
  status     text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'cancelled')),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  check (from_id <> to_id and give_card <> get_card)
);
create index if not exists s1_trades_from on public.s1_trades (from_id, status);
create index if not exists s1_trades_to   on public.s1_trades (to_id, status);
create unique index if not exists s1_trades_one_pending
  on public.s1_trades (from_id, to_id, give_card, get_card) where status = 'pending';
alter table public.s1_trades enable row level security;
revoke all on public.s1_trades from anon, authenticated;

-- How many copies of a card a booklet holds.
create or replace function public.s1_copies(p_state jsonb, p_card int)
returns int language sql immutable set search_path = public as $$
  select s1_int(p_state -> 'owned' -> p_card::text);
$$;

-- A booklet with p_n copies of a card added (or taken away, when negative). A card with no copies left is removed.
create or replace function public.s1_move(p_state jsonb, p_card int, p_n int)
returns jsonb language sql immutable set search_path = public as $$
  select jsonb_build_object(
    'total', s1_int(p_state -> 'total'),
    'owned', case when s1_copies(p_state, p_card) + p_n > 0
                  then o.owned || jsonb_build_object(p_card::text, s1_copies(p_state, p_card) + p_n)
                  else o.owned - p_card::text end)
  from (select case when jsonb_typeof(p_state -> 'owned') = 'object'
                    then p_state -> 'owned' else '{}'::jsonb end as owned) o;
$$;

-- Trade up: 5 cards of one rarity become 1 random card of the next rarity up.
-- p_cards lists the 5 card numbers; a number may be repeated when the player has several copies.
create or replace function public.s1_trade_up(p_token text, p_cards int[])
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a      s1_accounts%rowtype;
  v_r    int;
  v_card int;
  v_new  int;
  v_st   jsonb;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token) for update;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  if coalesce(cardinality(p_cards), 0) <> 5
     or (select count(*) from unnest(p_cards) x join s1_cards c on c.id = x) <> 5 then
    return json_build_object('ok', false, 'error', 'BAD_CARDS');
  end if;
  if (select count(distinct c.r) from s1_cards c where c.id = any (p_cards)) <> 1 then
    return json_build_object('ok', false, 'error', 'NOT_SAME_RARITY');
  end if;
  select c.r into v_r from s1_cards c where c.id = p_cards[1];
  if v_r <= 1 then
    return json_build_object('ok', false, 'error', 'TOP_RARITY');
  end if;
  v_st := a.state;
  foreach v_card in array p_cards loop
    if s1_copies(v_st, v_card) < 1 then
      return (s1_account_json(a) || jsonb_build_object('ok', false, 'error', 'NOT_OWNED'))::json;
    end if;
    v_st := s1_move(v_st, v_card, -1);
  end loop;
  select c.id into v_new from s1_cards c where c.r = v_r - 1 order by random() limit 1;
  if v_new is null then
    return json_build_object('ok', false, 'error', 'TOP_RARITY');
  end if;
  update s1_accounts set state = s1_move(v_st, v_new, 1), updated_at = now()
  where id = a.id returning * into a;
  return (s1_account_json(a) || jsonb_build_object('card', v_new))::json;
end $$;

-- A player's waiting offers (both ways) and their last few answers, seen from their side:
-- "give" is the card they would hand over, "get" the card they would receive.
create or replace function public.s1_trade_list(p_token text)
returns json language plpgsql stable security definer set search_path = public, extensions as $$
declare
  a s1_accounts%rowtype;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token);
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  return (s1_account_json(a) || jsonb_build_object('trades', coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', t.id, 'dir', case when t.to_id = a.id then 'in' else 'out' end, 'who', o.username,
             'give', case when t.to_id = a.id then t.get_card else t.give_card end,
             'get',  case when t.to_id = a.id then t.give_card else t.get_card end,
             'status', t.status, 'at', coalesce(t.decided_at, t.created_at),
             'ready', s1_copies(f.state, t.give_card) > 0 and s1_copies(g.state, t.get_card) > 0)
           order by t.status = 'pending' desc, coalesce(t.decided_at, t.created_at) desc)
    from (
      (select * from s1_trades
       where (from_id = a.id or to_id = a.id) and status = 'pending' and created_at > now() - interval '7 days'
       order by created_at desc limit 60)
      union all
      (select * from s1_trades
       where (from_id = a.id or to_id = a.id) and status in ('accepted', 'declined')
         and decided_at > now() - interval '7 days'
       order by decided_at desc limit 8)
    ) t
    join s1_accounts f on f.id = t.from_id
    join s1_accounts g on g.id = t.to_id
    join s1_accounts o on o.id = case when t.to_id = a.id then t.from_id else t.to_id end), '[]'::jsonb)))::json;
end $$;

-- Offer a trade to another player. Up to 10 offers can wait at the same time.
create or replace function public.s1_trade_offer(p_token text, p_username text, p_give int, p_get int)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a s1_accounts%rowtype;
  b s1_accounts%rowtype;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token) for no key update;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  select * into b from s1_accounts where username_key = lower(btrim(coalesce(p_username, '')));
  if not found or b.id = a.id then
    return json_build_object('ok', false, 'error', 'NO_PLAYER');
  end if;
  if p_give is null or p_get is null or p_give = p_get
     or (select count(*) from s1_cards where id in (p_give, p_get)) <> 2 then
    return json_build_object('ok', false, 'error', 'BAD_CARDS');
  end if;
  if (select count(distinct r) from s1_cards where id in (p_give, p_get)) <> 1 then
    return json_build_object('ok', false, 'error', 'NOT_SAME_RARITY');
  end if;
  if s1_copies(a.state, p_give) < 1 then
    return json_build_object('ok', false, 'error', 'NOT_OWNED');
  end if;
  if s1_copies(b.state, p_get) < 1 then
    return json_build_object('ok', false, 'error', 'THEY_DONT_HAVE');
  end if;
  -- old offers and old answers are thrown away here
  delete from s1_trades where id in (select id from s1_trades
    where coalesce(decided_at, created_at) < now() - interval '7 days' for update skip locked);
  if (select count(*) from s1_trades where from_id = a.id and status = 'pending') >= 10 then
    return json_build_object('ok', false, 'error', 'TOO_MANY');
  end if;
  insert into s1_trades (from_id, to_id, give_card, get_card) values (a.id, b.id, p_give, p_get)
  on conflict do nothing;
  if not found then
    return json_build_object('ok', false, 'error', 'ALREADY_SENT');
  end if;
  return json_build_object('ok', true);
end $$;

-- Accept or decline an offer you received. Accepting swaps the two cards in one step, or not at all.
create or replace function public.s1_trade_answer(p_token text, p_trade bigint, p_accept boolean)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me uuid := s1_account_by_token(p_token);
  t    s1_trades%rowtype;
  a    s1_accounts%rowtype;   -- made the offer
  b    s1_accounts%rowtype;   -- answers it
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  select * into t from s1_trades where id = p_trade and to_id = v_me;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_TRADE');
  end if;
  -- lock both booklets, always in the same order, then look at the offer again
  perform 1 from s1_accounts where id in (t.from_id, t.to_id) order by id for no key update;
  select * into t from s1_trades
  where id = p_trade and to_id = v_me and status = 'pending' and created_at > now() - interval '7 days' for update;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_TRADE');
  end if;
  select * into a from s1_accounts where id = t.from_id;
  select * into b from s1_accounts where id = t.to_id;
  if not coalesce(p_accept, false) then
    update s1_trades set status = 'declined', decided_at = now() where id = t.id;
    return s1_account_json(b)::json;
  end if;
  if s1_copies(b.state, t.get_card) < 1 then
    return json_build_object('ok', false, 'error', 'NOT_OWNED');
  end if;
  if s1_copies(a.state, t.give_card) < 1 then
    return json_build_object('ok', false, 'error', 'THEY_DONT_HAVE');
  end if;
  if (select count(distinct r) from s1_cards where id in (t.give_card, t.get_card)) <> 1 then
    return json_build_object('ok', false, 'error', 'NOT_SAME_RARITY');
  end if;
  update s1_accounts set state = s1_move(s1_move(a.state, t.give_card, -1), t.get_card, 1), updated_at = now()
  where id = a.id;
  update s1_accounts set state = s1_move(s1_move(b.state, t.get_card, -1), t.give_card, 1), updated_at = now()
  where id = b.id returning * into b;
  update s1_trades set status = 'accepted', decided_at = now() where id = t.id;
  return (s1_account_json(b) || jsonb_build_object('card', t.give_card))::json;
end $$;

-- Take back an offer you made.
create or replace function public.s1_trade_cancel(p_token text, p_trade bigint)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me uuid := s1_account_by_token(p_token);
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  update s1_trades set status = 'cancelled', decided_at = now()
  where id = p_trade and from_id = v_me and status = 'pending';
  if not found then
    return json_build_object('ok', false, 'error', 'NO_TRADE');
  end if;
  return json_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- Guess the Leader (1 against 1)

-- One row per game. a made the room, b joined it.
-- waiting: one player, looking for another. picking: both are choosing their secret card. playing. over. cancelled.
-- The secret cards (a_card, b_card) are only sent to their owner until the game is over: see s1_gl_json.
create table if not exists public.s1_gl_rooms (
  id         bigint generated always as identity primary key,
  code       text not null unique,                  -- what a friend types to join
  private    boolean not null default false,        -- false: anyone looking for a quick match may be put in it
  a_id       uuid not null references public.s1_accounts(id) on delete cascade,
  b_id       uuid references public.s1_accounts(id) on delete cascade,
  status     text not null default 'waiting' check (status in ('waiting', 'picking', 'playing', 'over', 'cancelled')),
  a_card     int,
  b_card     int,
  turn       uuid,                                  -- whose turn it is to ask or guess
  phase      text not null default 'ask' check (phase in ('ask', 'answer')),   -- answer: the other player must answer first
  deadline   timestamptz,
  a_miss     int not null default 0,                -- turns missed because the time ran out
  b_miss     int not null default 0,
  a_seen     timestamptz not null default now(),    -- last sign of life
  b_seen     timestamptz not null default now(),
  a_back     timestamptz not null default now(),    -- when they last came back after being away
  b_back     timestamptz not null default now(),
  winner     uuid,
  reason     text,                                  -- guess, wrong, left, away, timeout; for cancelled: left, no_pick, expired
  guess_card int,
  next_id    bigint references public.s1_gl_rooms(id) on delete set null,      -- the rematch
  created_at timestamptz not null default now(),
  ended_at   timestamptz,
  check (a_id <> b_id)
);
create index if not exists s1_gl_rooms_a on public.s1_gl_rooms (a_id, status);
create index if not exists s1_gl_rooms_b on public.s1_gl_rooms (b_id, status);

-- The questions of a game. answer: 1 yes, 0 no, 2 I don't know, 3 not answered in time.
-- body is null when a player let their turn pass.
create table if not exists public.s1_gl_msgs (
  id         bigint generated always as identity primary key,
  room_id    bigint not null references public.s1_gl_rooms(id) on delete cascade,
  account_id uuid   not null references public.s1_accounts(id) on delete cascade,
  body       text check (char_length(body) between 1 and 200),
  answer     smallint check (answer between 0 and 3),
  created_at timestamptz not null default now()
);
create index if not exists s1_gl_msgs_room on public.s1_gl_msgs (room_id, id);

create table if not exists public.s1_gl_stats (
  account_id uuid primary key references public.s1_accounts(id) on delete cascade,
  wins       int not null default 0,
  losses     int not null default 0
);

alter table public.s1_gl_rooms enable row level security;
alter table public.s1_gl_msgs  enable row level security;
alter table public.s1_gl_stats enable row level security;
revoke all on public.s1_gl_rooms, public.s1_gl_msgs, public.s1_gl_stats from anon, authenticated;

-- Seconds allowed for each step, how many missed turns lose the game, and how long a player may be away.
create or replace function public.s1_gl_rule(p text)
returns int language sql immutable as $$
  select case p when 'pick' then 120 when 'ask' then 90 when 'answer' then 60 when 'misses' then 3 when 'away' then 90 end;
$$;

-- End a game and count it as a win and a loss. There are no rewards.
-- A game someone left before 2 questions were asked is not counted, unless it ended with a guess.
create or replace function public.s1_gl_finish(p_room bigint, p_winner uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare
  r s1_gl_rooms%rowtype;
begin
  select * into r from s1_gl_rooms where id = p_room;
  if p_reason in ('guess', 'wrong')
     or (select count(*) from s1_gl_msgs where room_id = r.id and body is not null) >= 2 then
    insert into s1_gl_stats as s (account_id, wins, losses)
    select x.id, (x.id = p_winner)::int, (x.id <> p_winner)::int
    from (values (r.a_id), (r.b_id)) x(id) order by x.id
    on conflict (account_id) do update
      set wins = s.wins + excluded.wins, losses = s.losses + excluded.losses;
  end if;
  update s1_gl_rooms
  set status = 'over', winner = p_winner, reason = p_reason, ended_at = now(), deadline = null
  where id = r.id;
end $$;

-- Lock a game the player is in, note that they are here, and apply everything the clock has decided meanwhile.
-- There is no background job: whichever player's game asks next moves the clock on.
create or replace function public.s1_gl_enter(p_me uuid, p_room bigint)
returns public.s1_gl_rooms language plpgsql security definer set search_path = public as $$
declare
  r       s1_gl_rooms%rowtype;
  v_other uuid;
begin
  select * into r from s1_gl_rooms where id = p_room and p_me in (a_id, b_id) for update;
  if not found then
    return null;
  end if;
  if r.status in ('over', 'cancelled') then
    return r;
  end if;
  if p_me = r.a_id then
    update s1_gl_rooms set a_back = case when a_seen < now() - interval '25 seconds' then now() else a_back end, a_seen = now()
    where id = r.id returning * into r;
  else
    update s1_gl_rooms set b_back = case when b_seen < now() - interval '25 seconds' then now() else b_back end, b_seen = now()
    where id = r.id returning * into r;
  end if;

  if r.status = 'picking' and r.deadline < now() - interval '2 seconds' then
    update s1_gl_rooms set status = 'cancelled', reason = 'no_pick', ended_at = now() where id = r.id;
  elsif r.status = 'playing' then
    v_other := case when p_me = r.a_id then r.b_id else r.a_id end;
    -- the other player has been gone too long, counted from when this one was here to see it
    if greatest(case when p_me = r.a_id then r.b_seen else r.a_seen end,
                case when p_me = r.a_id then r.a_back else r.b_back end)
       < now() - make_interval(secs => s1_gl_rule('away')) then
      perform s1_gl_finish(r.id, p_me, 'away');
    elsif r.deadline < now() - interval '2 seconds' then
      if r.phase = 'ask' then
        -- no question in time: the turn passes
        insert into s1_gl_msgs (room_id, account_id) values (r.id, r.turn);
        update s1_gl_rooms
        set a_miss = a_miss + (turn = a_id)::int, b_miss = b_miss + (turn = b_id)::int,
            turn = case when turn = a_id then b_id else a_id end,
            deadline = now() + make_interval(secs => s1_gl_rule('ask'))
        where id = r.id returning * into r;
      else
        -- no answer in time: the player who asked may ask again
        update s1_gl_msgs set answer = 3 where room_id = r.id and answer is null and body is not null;
        update s1_gl_rooms
        set a_miss = a_miss + (turn = b_id)::int, b_miss = b_miss + (turn = a_id)::int,
            phase = 'ask', deadline = now() + make_interval(secs => s1_gl_rule('ask'))
        where id = r.id returning * into r;
      end if;
      if r.a_miss >= s1_gl_rule('misses') then
        perform s1_gl_finish(r.id, r.b_id, 'timeout');
      elsif r.b_miss >= s1_gl_rule('misses') then
        perform s1_gl_finish(r.id, r.a_id, 'timeout');
      end if;
    end if;
  end if;
  select * into r from s1_gl_rooms where id = r.id;
  return r;
end $$;

create or replace function public.s1_gl_player(p_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('name', a.username, 'wins', coalesce(s.wins, 0), 'losses', coalesce(s.losses, 0))
  from s1_accounts a left join s1_gl_stats s on s.account_id = a.id where a.id = p_id;
$$;

-- A game as one player may see it. The other player's card is left out until the game is over;
-- while playing, only the fact that they have chosen one is told.
create or replace function public.s1_gl_json(r public.s1_gl_rooms, p_me uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ok', true, 'me', s1_gl_player(p_me), 'room', case when r.id is null then null else jsonb_build_object(
    'id', r.id, 'code', r.code, 'private', r.private, 'status', r.status, 'reason', r.reason,
    'opp', s1_gl_player(x.opp),
    'opp_here', x.opp_seen > now() - interval '15 seconds',
    'opp_gone', extract(epoch from now() - x.opp_seen)::int,
    'my_card', x.my_card,
    'opp_ready', x.opp_card is not null,
    'opp_card', case when r.status = 'over' then x.opp_card end,
    'my_turn', r.turn = p_me,
    'phase', r.phase,
    'left', greatest(0, ceil(extract(epoch from r.deadline - now())))::int,
    'of', case when r.status = 'picking' then s1_gl_rule('pick') else s1_gl_rule(r.phase) end,
    'my_miss', x.my_miss, 'opp_miss', x.opp_miss, 'max_miss', s1_gl_rule('misses'),
    'won', case when r.status = 'over' then r.winner = p_me end,
    'guess', case when r.status = 'over' then r.guess_card end,
    'rematch', case when r.status = 'over' then (
      select jsonb_build_object('id', n.id, 'mine', n.a_id = p_me) from s1_gl_rooms n where n.id = r.next_id and n.status = 'waiting') end,
    'msgs', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'me', m.account_id = p_me, 't', m.body, 'a', m.answer) order by m.id)
                      from s1_gl_msgs m where m.room_id = r.id), '[]'::jsonb)) end)
  from (select case when p_me = r.a_id then r.b_id else r.a_id end as opp,
               case when p_me = r.a_id then r.b_seen else r.a_seen end as opp_seen,
               case when p_me = r.a_id then r.a_card else r.b_card end as my_card,
               case when p_me = r.a_id then r.b_card else r.a_card end as opp_card,
               case when p_me = r.a_id then r.a_miss else r.b_miss end as my_miss,
               case when p_me = r.a_id then r.b_miss else r.a_miss end as opp_miss) x;
$$;

-- The game a player is in right now, if any.
create or replace function public.s1_gl_active(p_me uuid)
returns bigint language sql stable security definer set search_path = public as $$
  select id from s1_gl_rooms
  where p_me in (a_id, b_id) and (status in ('picking', 'playing') or (status = 'waiting' and created_at > now() - interval '30 minutes'))
  order by id desc limit 1;
$$;

-- Everything the screen needs. Without p_room: the game the player is in, or none.
create or replace function public.s1_gl_state(p_token text, p_room bigint default null)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me uuid := s1_account_by_token(p_token);
  r    s1_gl_rooms%rowtype;
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  r := s1_gl_enter(v_me, coalesce(p_room, s1_gl_active(v_me)));   -- a step of its own, so the answer below sees what it changed
  return s1_gl_json(r, v_me)::json;
end $$;

-- A new room with a fresh code.
create or replace function public.s1_gl_new(p_me uuid, p_private boolean)
returns bigint language plpgsql security definer set search_path = public, extensions as $$
declare
  v_code text;
  v_id   bigint;
begin
  loop
    select string_agg(substr('ABCDEFGHJKMNPQRSTUVWXYZ23456789', 1 + get_byte(b, i) % 31, 1), '') into v_code
    from (select gen_random_bytes(5) as b) x, generate_series(0, 4) i;
    insert into s1_gl_rooms (code, private, a_id) values (v_code, p_private, p_me)
    on conflict (code) do nothing returning id into v_id;
    exit when v_id is not null;
  end loop;
  return v_id;
end $$;

-- Put a player in a waiting room and start the choosing.
create or replace function public.s1_gl_seat(p_me uuid, p_room bigint)
returns void language sql security definer set search_path = public as $$
  update s1_gl_rooms
  set b_id = p_me, b_seen = now(), b_back = now(), status = 'picking',
      deadline = now() + make_interval(secs => s1_gl_rule('pick'))
  where id = p_room and status = 'waiting' and b_id is null and a_id <> p_me;
$$;

-- Get into a game. p_mode: 'quick' (anyone), 'create' (a private room), 'join' (p_code), 'rematch' (p_room: the finished game).
-- A player is in one game at a time: whoever already has one gets that one back.
create or replace function public.s1_gl_play(p_token text, p_mode text, p_code text default null, p_room bigint default null)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a      s1_accounts%rowtype;
  o      s1_gl_rooms%rowtype;
  r      s1_gl_rooms%rowtype;
  v_room bigint;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token);
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  perform pg_advisory_xact_lock(7311001);   -- one at a time, so two players can't both miss each other or take one seat
  v_room := s1_gl_active(a.id);
  -- a room where this player only waits does not stop them from joining a friend
  if v_room is not null and p_mode in ('join', 'rematch') then
    update s1_gl_rooms set status = 'cancelled', reason = 'left', ended_at = now()
    where id = v_room and status = 'waiting' and code <> upper(btrim(coalesce(p_code, '')));
    if found then v_room := null; end if;
  end if;
  if v_room is not null then
    r := s1_gl_enter(a.id, v_room);
    return (s1_gl_json(r, a.id) || jsonb_build_object('resumed', true))::json;
  end if;
  if not exists (select 1 from s1_cards c where s1_copies(a.state, c.id) > 0) then
    return json_build_object('ok', false, 'error', 'NO_CARDS');
  end if;
  delete from s1_gl_rooms where created_at < now() - interval '7 days';

  if p_mode = 'quick' then
    select id into v_room from s1_gl_rooms
    where status = 'waiting' and not private and a_id <> a.id and a_seen > now() - interval '15 seconds'
    order by created_at limit 1 for update;
    if v_room is not null then
      perform s1_gl_seat(a.id, v_room);
    else
      v_room := s1_gl_new(a.id, false);
    end if;
  elsif p_mode = 'create' then
    v_room := s1_gl_new(a.id, true);
  elsif p_mode = 'join' then
    select * into o from s1_gl_rooms where code = upper(btrim(coalesce(p_code, ''))) for update;
    if not found or o.status = 'cancelled' or o.created_at < now() - interval '30 minutes' then
      return json_build_object('ok', false, 'error', 'NO_ROOM');
    end if;
    if o.status <> 'waiting' then
      return json_build_object('ok', false, 'error', 'FULL');
    end if;
    perform s1_gl_seat(a.id, o.id);
    v_room := o.id;
  elsif p_mode = 'rematch' then
    select * into o from s1_gl_rooms where id = p_room and status = 'over' and a.id in (a_id, b_id) for update;
    if not found then
      return json_build_object('ok', false, 'error', 'NO_ROOM');
    end if;
    select id into v_room from s1_gl_rooms where id = o.next_id and status = 'waiting' and a_id <> a.id for update;
    if v_room is not null then
      perform s1_gl_seat(a.id, v_room);
    else
      v_room := s1_gl_new(a.id, true);
      update s1_gl_rooms set next_id = v_room where id = o.id;
    end if;
  else
    return json_build_object('ok', false, 'error', 'BAD_MODE');
  end if;
  r := s1_gl_enter(a.id, v_room);
  return s1_gl_json(r, a.id)::json;
end $$;

-- Choose the secret card, from the player's own collection. It can be changed until both have chosen; then the game starts.
create or replace function public.s1_gl_pick(p_token text, p_room bigint, p_card int)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me uuid := s1_account_by_token(p_token);
  r    s1_gl_rooms%rowtype;
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  r := s1_gl_enter(v_me, p_room);
  if r.id is null or r.status <> 'picking' then
    return (s1_gl_json(r, v_me) || '{"ok": false, "error": "TOO_LATE"}')::json;
  end if;
  if not exists (select 1 from s1_cards where id = p_card)
     or s1_copies((select state from s1_accounts where id = v_me), p_card) < 1 then
    return (s1_gl_json(r, v_me) || '{"ok": false, "error": "NOT_OWNED"}')::json;
  end if;
  update s1_gl_rooms
  set a_card = case when a_id = v_me then p_card else a_card end,
      b_card = case when b_id = v_me then p_card else b_card end
  where id = r.id returning * into r;
  if r.a_card is not null and r.b_card is not null then
    update s1_gl_rooms
    set status = 'playing', phase = 'ask', turn = case when random() < 0.5 then a_id else b_id end,
        deadline = now() + make_interval(secs => s1_gl_rule('ask') + 5)   -- a few seconds to look around first
    where id = r.id returning * into r;
  end if;
  return s1_gl_json(r, v_me)::json;
end $$;

-- Ask the one question of this turn. Any text: the other player answers it themselves.
create or replace function public.s1_gl_ask(p_token text, p_room bigint, p_text text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me   uuid := s1_account_by_token(p_token);
  v_text text := btrim(regexp_replace(coalesce(p_text, ''), '\s+', ' ', 'g'));
  r      s1_gl_rooms%rowtype;
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  r := s1_gl_enter(v_me, p_room);
  if r.id is null or r.status <> 'playing' or r.phase <> 'ask' or r.turn <> v_me then
    return (s1_gl_json(r, v_me) || '{"ok": false, "error": "NOT_YOUR_TURN"}')::json;
  end if;
  if char_length(v_text) not between 1 and 200 then
    return (s1_gl_json(r, v_me) || '{"ok": false, "error": "BAD_TEXT"}')::json;
  end if;
  insert into s1_gl_msgs (room_id, account_id, body) values (r.id, v_me, v_text);
  update s1_gl_rooms set phase = 'answer', deadline = now() + make_interval(secs => s1_gl_rule('answer'))
  where id = r.id returning * into r;
  return s1_gl_json(r, v_me)::json;
end $$;

-- Answer the waiting question: 1 yes, 0 no, 2 I don't know. Then it is the answering player's turn to ask.
create or replace function public.s1_gl_answer(p_token text, p_room bigint, p_msg bigint, p_answer int)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me uuid := s1_account_by_token(p_token);
  r    s1_gl_rooms%rowtype;
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  r := s1_gl_enter(v_me, p_room);
  if r.id is null or r.status <> 'playing' or r.phase <> 'answer' or r.turn = v_me then
    return (s1_gl_json(r, v_me) || '{"ok": false, "error": "NOT_YOUR_TURN"}')::json;
  end if;
  if p_answer is null or p_answer not in (0, 1, 2) then
    return (s1_gl_json(r, v_me) || '{"ok": false, "error": "BAD_ANSWER"}')::json;
  end if;
  update s1_gl_msgs set answer = p_answer
  where id = p_msg and room_id = r.id and answer is null and body is not null and account_id <> v_me;
  if not found then
    return (s1_gl_json(r, v_me) || '{"ok": false, "error": "NOT_YOUR_TURN"}')::json;
  end if;
  update s1_gl_rooms set phase = 'ask', turn = v_me, deadline = now() + make_interval(secs => s1_gl_rule('ask'))
  where id = r.id returning * into r;
  return s1_gl_json(r, v_me)::json;
end $$;

-- Name the other player's leader, on your own turn. Right wins the game, wrong loses it.
create or replace function public.s1_gl_guess(p_token text, p_room bigint, p_card int)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me  uuid := s1_account_by_token(p_token);
  r     s1_gl_rooms%rowtype;
  v_opp uuid;
  v_hit boolean;
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  r := s1_gl_enter(v_me, p_room);
  if r.id is null or r.status <> 'playing' or r.phase <> 'ask' or r.turn <> v_me then
    return (s1_gl_json(r, v_me) || '{"ok": false, "error": "NOT_YOUR_TURN"}')::json;
  end if;
  if not exists (select 1 from s1_cards where id = p_card) then
    return (s1_gl_json(r, v_me) || '{"ok": false, "error": "BAD_CARD"}')::json;
  end if;
  v_opp := case when v_me = r.a_id then r.b_id else r.a_id end;
  v_hit := p_card = case when v_me = r.a_id then r.b_card else r.a_card end;
  update s1_gl_rooms set guess_card = p_card where id = r.id;
  perform s1_gl_finish(r.id, case when v_hit then v_me else v_opp end, case when v_hit then 'guess' else 'wrong' end);
  select * into r from s1_gl_rooms where id = r.id;
  return s1_gl_json(r, v_me)::json;
end $$;

-- Leave: before the game starts it is called off; during the game the other player wins.
create or replace function public.s1_gl_leave(p_token text, p_room bigint)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me uuid := s1_account_by_token(p_token);
  r    s1_gl_rooms%rowtype;
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  r := s1_gl_enter(v_me, p_room);
  if r.status in ('waiting', 'picking') then
    update s1_gl_rooms set status = 'cancelled', reason = 'left', ended_at = now() where id = r.id;
  elsif r.status = 'playing' then
    perform s1_gl_finish(r.id, case when v_me = r.a_id then r.b_id else r.a_id end, 'left');
  end if;
  select * into r from s1_gl_rooms where id = p_room and v_me in (a_id, b_id);
  return s1_gl_json(r, v_me)::json;
end $$;

-- Helpers: never callable through the API.
revoke execute on function
  public.s1_int(jsonb), public.s1_hash(text), public.s1_account_by_token(text),
  public.s1_account_json(public.s1_accounts), public.s1_admin_ok(text), public.s1_admin_set_password(text),
  public.s1_chat_day(), public.s1_copies(jsonb, int), public.s1_move(jsonb, int, int),
  public.s1_gl_rule(text), public.s1_gl_finish(bigint, uuid, text), public.s1_gl_enter(uuid, bigint), public.s1_gl_player(uuid),
  public.s1_gl_json(public.s1_gl_rooms, uuid), public.s1_gl_active(uuid), public.s1_gl_new(uuid, boolean), public.s1_gl_seat(uuid, bigint)
from public, anon, authenticated;

-- What the game and the admin page may call.
revoke execute on function
  public.s1_signup(text, text), public.s1_login(text, text), public.s1_session(text), public.s1_logout(text),
  public.s1_open(text), public.s1_reset(text), public.s1_redeem(text, text), public.s1_request(text),
  public.s1_leaderboard(), public.s1_chat_list(text, bigint), public.s1_chat_send(text, text, bigint),
  public.s1_chat_react(text, bigint, text),
  public.s1_trade_up(text, int[]), public.s1_trade_list(text), public.s1_trade_offer(text, text, int, int),
  public.s1_trade_answer(text, bigint, boolean), public.s1_trade_cancel(text, bigint),
  public.s1_gl_state(text, bigint), public.s1_gl_play(text, text, text, bigint), public.s1_gl_pick(text, bigint, int),
  public.s1_gl_ask(text, bigint, text), public.s1_gl_answer(text, bigint, bigint, int), public.s1_gl_guess(text, bigint, int),
  public.s1_gl_leave(text, bigint),
  public.s1_admin_login(text), public.s1_admin_logout(text), public.s1_admin_dashboard(text),
  public.s1_admin_new_codes(text, int, int), public.s1_admin_delete_code(text, text),
  public.s1_admin_grant(text, text, int), public.s1_admin_decide(text, bigint, boolean, int)
from public;
grant execute on function
  public.s1_signup(text, text), public.s1_login(text, text), public.s1_session(text), public.s1_logout(text),
  public.s1_open(text), public.s1_reset(text), public.s1_redeem(text, text), public.s1_request(text),
  public.s1_leaderboard(), public.s1_chat_list(text, bigint), public.s1_chat_send(text, text, bigint),
  public.s1_chat_react(text, bigint, text),
  public.s1_trade_up(text, int[]), public.s1_trade_list(text), public.s1_trade_offer(text, text, int, int),
  public.s1_trade_answer(text, bigint, boolean), public.s1_trade_cancel(text, bigint),
  public.s1_gl_state(text, bigint), public.s1_gl_play(text, text, text, bigint), public.s1_gl_pick(text, bigint, int),
  public.s1_gl_ask(text, bigint, text), public.s1_gl_answer(text, bigint, bigint, int), public.s1_gl_guess(text, bigint, int),
  public.s1_gl_leave(text, bigint),
  public.s1_admin_login(text), public.s1_admin_logout(text), public.s1_admin_dashboard(text),
  public.s1_admin_new_codes(text, int, int), public.s1_admin_delete_code(text, text),
  public.s1_admin_grant(text, text, int), public.s1_admin_decide(text, bigint, boolean, int)
to anon, authenticated;

-- Make the API notice the new functions straight away.
notify pgrst, 'reload schema';
