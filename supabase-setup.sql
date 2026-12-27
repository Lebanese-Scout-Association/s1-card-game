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
-- 2026-12-24: Icons: Abdlhaleem Dimassi (92), Saida 1 group leader 2023-2024, icon.
-- 2026-12-24: Ones to Watch: Ahmad Kayello (93), leader of a perfect pack of 37.
-- 2026-12-24: Ones to Watch: Adnan Doha (94), won the Green Shield.
-- 2026-12-26: Saida 1: Ahmad Wehbe (95), Cubs, common.
select id, case when id in (86, 87, 88, 91, 92) then 1
                when id between 67 and 85 then 2
                when id in (89, 90, 93, 94) then 3
                when id between 22 and 37 or id in (16, 51) then 4
                when id in (1, 3, 9, 10, 17, 18, 21, 38, 40, 42, 46, 48, 52, 55, 58, 62, 63, 65, 66) then 5
                else 6 end
from generate_series(1, 95) as id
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
-- Odds per card (its weight): icon 1, legendary 2, ones to watch 3, epic 4, rare 12, common 20 (the same weights the game shows).
-- 2026-12-24: steeper than before (it was the rarity number 1-6), so the booklet takes longer to finish.
-- 2026-12-26: harder again (rare 6 -> 12, common 8 -> 20): the top rarities come about half as often, ~2,400 packs to finish.
create or replace function public.s1_weight(p_r int)
returns int language sql immutable as $$
  select case p_r when 1 then 1 when 2 then 2 when 3 then 3 when 4 then 4 when 5 then 12 else 20 end
$$;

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
  -- the smallest key wins, and a card wins in proportion to the number it is divided by: its weight
  select c.id into v_card from s1_cards c order by -ln(1.0 - random()) / s1_weight(c.r) limit 1;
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

-- Helpers: never callable through the API.
revoke execute on function
  public.s1_int(jsonb), public.s1_hash(text), public.s1_account_by_token(text),
  public.s1_account_json(public.s1_accounts), public.s1_admin_ok(text), public.s1_admin_set_password(text),
  public.s1_chat_day()
from public, anon, authenticated;

-- What the game and the admin page may call.
revoke execute on function
  public.s1_signup(text, text), public.s1_login(text, text), public.s1_session(text), public.s1_logout(text),
  public.s1_open(text), public.s1_reset(text), public.s1_redeem(text, text), public.s1_request(text),
  public.s1_leaderboard(), public.s1_chat_list(text, bigint), public.s1_chat_send(text, text, bigint),
  public.s1_chat_react(text, bigint, text),
  public.s1_admin_login(text), public.s1_admin_logout(text), public.s1_admin_dashboard(text),
  public.s1_admin_new_codes(text, int, int), public.s1_admin_delete_code(text, text),
  public.s1_admin_grant(text, text, int), public.s1_admin_decide(text, bigint, boolean, int)
from public;
grant execute on function
  public.s1_signup(text, text), public.s1_login(text, text), public.s1_session(text), public.s1_logout(text),
  public.s1_open(text), public.s1_reset(text), public.s1_redeem(text, text), public.s1_request(text),
  public.s1_leaderboard(), public.s1_chat_list(text, bigint), public.s1_chat_send(text, text, bigint),
  public.s1_chat_react(text, bigint, text),
  public.s1_admin_login(text), public.s1_admin_logout(text), public.s1_admin_dashboard(text),
  public.s1_admin_new_codes(text, int, int), public.s1_admin_delete_code(text, text),
  public.s1_admin_grant(text, text, int), public.s1_admin_decide(text, bigint, boolean, int)
to anon, authenticated;

-- Make the API notice the new functions straight away.
notify pgrst, 'reload schema';

-- ---------------------------------------------------------------- challenges (quiz)

-- Questions about the leaders. The database picks each question and checks the answer, so the page never
-- holds the right answer. 5 points for a right answer; every 50 points become 1 extra pack. No daily limit.
-- The names, roles and groups below are a copy of the CARDS list in index.html: keep them in step when cards change.
create table if not exists public.s1_card_info (
  id   int primary key,
  name text not null,
  role text,
  grp  text not null
);
insert into public.s1_card_info (id, name, role, grp) values
  (1, 'Ch. Raed Bsat', 'Boy Scout Leader', 'Saida 1'),
  (2, 'Ch. Amir Ghassani', 'Assistant Pack Leader', 'Saida 1'),
  (3, 'Ch. Majed Bernawi', 'Beavers Leader', 'Saida 1'),
  (4, 'Ch. Yara El Hassan', 'Assistant Pack Leader', 'Saida 1'),
  (5, 'Ch. Habib Sayyad', 'Assistant Rovers Leader', 'Saida 1'),
  (6, 'Ch. Ghida Makki', 'Assistant Pioneer Leader', 'Saida 1'),
  (7, 'Ch. Ahmad Antar', 'Assistant Rovers Leader', 'Saida 1'),
  (8, 'Ch. Salma Merhi', 'Assistant Girl Scout Leader', 'Saida 1'),
  (9, 'Ch. Lynn Hijazi', 'Pioneer Leader', 'Saida 1'),
  (10, 'Ch. Lana Hijazi', 'Girl Scout Leader', 'Saida 1'),
  (11, 'Ch. Joelle Wazni', 'Assistant Girl Scout Leader', 'Saida 1'),
  (12, 'Ch. Mhmd Aswad', 'Assistant Administration Leader', 'Saida 1'),
  (13, 'Ch. Ahmad Abou Zad', 'Assistant Pack Leader', 'Saida 1'),
  (14, 'Ch. Jad Issa', 'Assistant Boy Scout Leader', 'Saida 1'),
  (15, 'Ch. Saad Bittar', 'Assistant Administration Leader', 'Saida 1'),
  (16, 'Ch. Ibrahim Antar', 'Assistant Group Leader', 'Saida 1'),
  (17, 'Ch. Raseel Habash', 'Administration Leader', 'Saida 1'),
  (18, 'Ch. Hala Azzam', 'Pack Leader', 'Saida 1'),
  (19, 'Ch. Wassim El Zein', 'Assistant Boy Scout Leader', 'Saida 1'),
  (20, 'Ch. Abed Mobder', 'Assistant Beavers Leader', 'Saida 1'),
  (21, 'Ch. Ahmad Kayello', 'Rovers Leader', 'Saida 1'),
  (22, 'Ch. Kayed El Miari', 'South District Commissioner', 'South District'),
  (23, 'Ch. Karim El Yaman', 'Deputy District Commissioner', 'South District'),
  (24, 'Ch. Wael Wehbe', 'ADC · Leadership Development', 'South District'),
  (25, 'Ch. Mohammad Sabaa Aayun', 'ADC · Administration', 'South District'),
  (26, 'Ch. Mohammad Mikati', 'Deputy ADC · Administration', 'South District'),
  (27, 'Ch. Ahmad Ismail', 'ADC · Finance', 'South District'),
  (28, 'Ch. Sabine Bakhour', 'ADC · Public Relations & Media', 'South District'),
  (29, 'Ch. Farah Jbeily', 'ADC · Beavers', 'South District'),
  (30, 'Ch. Ghida Moussa', 'ADC · Cubs & Brownies', 'South District'),
  (31, 'Ch. Amira Dirani', 'ADC · Scouts & Guides', 'South District'),
  (32, 'Ch. Adnan Doha', 'ADC · Rovers & Rangers', 'South District'),
  (33, 'Ch. Haneen Hijazi', 'Group Leader · Saida 1', 'South District'),
  (34, 'Ch. Imad Sayyad', 'Group Leader · Saida 5', 'South District'),
  (35, 'Ch. Ibrahim Makari', 'Group Leader · Saida 6', 'South District'),
  (36, 'Ch. Rabih El Khalil', 'Assistant Band Leader', 'South District'),
  (37, 'Ch. Lara Hijazi', 'Assistant Group Leader · Saida 4', 'South District'),
  (38, 'Ch. Rabieh Dimassi', 'Administrative Leader · Saida 6', 'Saida 6'),
  (39, 'Ch. Mohammad Wehbe', 'Assistant Administrative Leader · Saida 6', 'Saida 6'),
  (40, 'Ch. Nadia Khashoun', 'Cub Pack Leader · Saida 6', 'Saida 6'),
  (41, 'Ch. Celine Hashem', 'Assistant Cub Pack Leader · Saida 6', 'Saida 6'),
  (42, 'Ch. Lea Mrad', 'Guides Unit Leader · Saida 6', 'Saida 6'),
  (43, 'Ch. Dima Hamdan', 'Assistant Guides Leader · Saida 6', 'Saida 6'),
  (44, 'Ch. Ibrahim Azzam', 'Assistant Scouts Leader · Saida 6', 'Saida 6'),
  (45, 'Ch. Abedelaziz Friejeh', 'Assistant Scouts Leader · Saida 6', 'Saida 6'),
  (46, 'Ch. Loudji Sharafelddine', 'Rangers Unit Leader · Saida 6', 'Saida 6'),
  (47, 'Ch. Raghd Al Sinn', 'Assistant Rangers Leader · Saida 6', 'Saida 6'),
  (48, 'Ch. Ali Jardali', 'Rovers Unit Leader · Saida 6', 'Saida 6'),
  (49, 'Ch. Mohammed Shehadeh', 'Assistant Rovers Leader · Saida 6', 'Saida 6'),
  (50, 'Ch. Abdulrahman El Iskandarani', 'Assistant Rovers Leader · Saida 6', 'Saida 6'),
  (51, 'Ch. Tala Ayoub', 'Assistant Group Leader · Saida 5', 'Saida 5'),
  (52, 'Ch. Mohammad Samhoun', 'Administrative Leader · Saida 5', 'Saida 5'),
  (53, 'Ch. Manar Mawed', 'Assistant Administrative Leader · Saida 5', 'Saida 5'),
  (54, 'Ch. Yasser Al-Bizri', 'Assistant Administrative Leader · Saida 5', 'Saida 5'),
  (55, 'Ch. Tala Akoum', 'Beavers Leader · Saida 5', 'Saida 5'),
  (56, 'Ch. Rayan Abu Al-Naja', 'Assistant Beavers Leader · Saida 5', 'Saida 5'),
  (57, 'Ch. Yara Zantout', 'Assistant Beavers Leader · Saida 5', 'Saida 5'),
  (58, 'Ch. Mariam Bsat', 'Cub Pack Leader · Saida 5', 'Saida 5'),
  (59, 'Ch. Khaled Al-Azzi', 'Assistant Cub Pack Leader · Saida 5', 'Saida 5'),
  (60, 'Ch. Tala Adlouni', 'Assistant Cub Pack Leader · Saida 5', 'Saida 5'),
  (61, 'Ch. Ahmad Al-Dirani', 'Assistant Cub Pack Leader · Saida 5', 'Saida 5'),
  (62, 'Ch. Reem Al-Gharbi', 'Girl Scout Leader · Saida 5', 'Saida 5'),
  (63, 'Ch. Abbas Ayoub', 'Boy Scout Leader · Saida 5', 'Saida 5'),
  (64, 'Ch. Jad Hanqir', 'Assistant Boy Scout Leader · Saida 5', 'Saida 5'),
  (65, 'Ch. Dunia Merhi', 'Pioneer Leader · Saida 5', 'Saida 5'),
  (66, 'Ch. Mohammad Al-Majzoub', 'Rover Leader · Saida 5', 'Saida 5'),
  (67, 'Ch. Paulette Al Ashkar', 'General Commissioner', 'General Commission'),
  (68, 'Ch. Elias Ghorra', 'Deputy General Commissioner', 'General Commission'),
  (69, 'Ch. Ahmad Younes', 'Administrative Commissioner', 'General Commission'),
  (70, 'Ch. Sara Nader', 'Assistant Administrative Commissioner', 'General Commission'),
  (71, 'Ch. Taha Harb', 'Finance Commissioner', 'General Commission'),
  (72, 'Ch. May Rizk', 'Public Relations & Media Commissioner', 'General Commission'),
  (73, 'Ch. Leila Mroueh', 'Assistant Public Relations & Media Commissioner', 'General Commission'),
  (74, 'Ch. Reem Wehbe', 'Leadership Development Commissioner', 'General Commission'),
  (75, 'Ch. Yara Al Zakka', 'Assistant Leadership Development Commissioner', 'General Commission'),
  (76, 'Ch. Nour Salem', 'Assistant Beavers Commissioner', 'General Commission'),
  (77, 'Ch. Mostafa Bsat', 'Cubs & Brownies Commissioner', 'General Commission'),
  (78, 'Ch. Charbel Chibani', 'Scouts & Guides Commissioner', 'General Commission'),
  (79, 'Ch. Abdel Hamid Al Mokdah', 'Assistant Scouts & Guides Commissioner', 'General Commission'),
  (80, 'Ch. Melissa Elias', 'Rovers & Rangers Commissioner', 'General Commission'),
  (81, 'Ch. Alaa Qablawi', 'Assistant Rovers & Rangers Commissioner', 'General Commission'),
  (82, 'Ch. Adel Rawas', 'Music Commissioner', 'General Commission'),
  (83, 'Ch. Karim Hamdan', 'Beirut Commissioner', 'General Commission'),
  (84, 'Ch. Jenny Shalghanian', 'Bekaa Commissioner', 'General Commission'),
  (85, 'Ch. Elie Haddad', 'Mount Lebanon Commissioner', 'General Commission'),
  (86, 'Ch. Mohamad Ghaddar', 'The one who started LSA in Saida', 'Icons'),
  (87, 'Ch. Hadi Hamoud', 'Group Leader 2000 till 2005', 'Icons'),
  (88, 'Linor Hariri', 'Won the Cubs Golden Star in 2015', 'Icons'),
  (89, 'Saad Bitar', 'Rovers First Band Leader 2025', 'Ones to Watch'),
  (90, 'Salma Merhi', 'Achieved the Rambler''s Badge', 'Ones to Watch'),
  (91, 'Ch. Tamer Ghaddar', 'S1 and SD Alumni', 'Icons'),
  (92, 'Abdlhaleem Dimassi', 'Saida 1 Group Leader 2023–2024', 'Icons'),
  (93, 'Ahmad Kayello', 'Leader of a Perfect Pack · 37 Members', 'Ones to Watch'),
  (94, 'Adnan Doha', 'Won the Green Shield', 'Ones to Watch'),
  (95, 'Ch. Ahmad Wehbe', 'Assistant Pack Leader', 'Saida 1')
on conflict (id) do update set name = excluded.name, role = excluded.role, grp = excluded.grp;

-- One row per player: their points, and the question they are on (card is null between questions).
create table if not exists public.s1_quiz (
  account_id uuid primary key references public.s1_accounts(id) on delete cascade,
  points     int not null default 0,          -- points not yet turned into a pack (0-49)
  card       int,
  kind       smallint,                        -- 1 guess the role, 2 guess the name, 3 guess the group
  right_at   smallint,                        -- position (0-3) of the right answer among the options
  opts       jsonb,
  asked_at   timestamptz,
  answered   int not null default 0,
  correct    int not null default 0
);
alter table public.s1_card_info enable row level security;
alter table public.s1_quiz      enable row level security;
revoke all on public.s1_card_info, public.s1_quiz from anon, authenticated;

-- The player's current question, or a new one. Asking again returns the same question: no re-rolling.
create or replace function public.s1_quiz_next(p_token text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me    uuid := s1_account_by_token(p_token);
  q       s1_quiz%rowtype;
  v_kind  int;
  v_card  int;
  v_right text;
  v_other text[];
  v_pos   int;
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  insert into s1_quiz (account_id) values (v_me) on conflict (account_id) do nothing;
  select * into q from s1_quiz where account_id = v_me for update;
  if q.card is null then
    v_kind := 1 + floor(random() * 3)::int;
    select i.id into v_card from s1_card_info i where v_kind <> 1 or i.role is not null order by random() limit 1;
    if v_kind = 1 then
      select i.role into v_right from s1_card_info i where i.id = v_card;
      v_other := array(select d.x from (select distinct i.role as x from s1_card_info i where i.role is not null and i.role <> v_right) d order by random() limit 3);
    elsif v_kind = 2 then
      select i.name into v_right from s1_card_info i where i.id = v_card;
      v_other := array(select d.x from (select distinct i.name as x from s1_card_info i where i.name <> v_right) d order by random() limit 3);
    else
      select i.grp into v_right from s1_card_info i where i.id = v_card;
      v_other := array(select d.x from (select distinct i.grp as x from s1_card_info i where i.grp <> v_right) d order by random() limit 3);
    end if;
    v_pos := floor(random() * 4)::int;
    update s1_quiz
    set card = v_card, kind = v_kind, right_at = v_pos, asked_at = now(),
        opts = to_jsonb(v_other[1:v_pos] || v_right || v_other[v_pos + 1:3])
    where account_id = v_me returning * into q;
  end if;
  return json_build_object('ok', true, 'points', q.points, 'card', q.card, 'kind', q.kind, 'options', q.opts,
    'name', case when q.kind <> 2 then (select i.name from s1_card_info i where i.id = q.card) end);
end $$;

-- Answer the current question with the position (0-3) of the chosen option.
create or replace function public.s1_quiz_answer(p_token text, p_choice int)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a     s1_accounts%rowtype;
  q     s1_quiz%rowtype;
  v_ok  boolean;
  v_pts int;
  v_tap boolean := false;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token) for update;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  select * into q from s1_quiz where account_id = a.id for update;
  if not found or q.card is null then
    return json_build_object('ok', false, 'error', 'NO_QUESTION');
  end if;
  if q.asked_at > now() - interval '1 second' then   -- nobody reads a question in under a second: slows scripts down
    return json_build_object('ok', false, 'error', 'TOO_FAST');
  end if;
  v_ok  := p_choice is not distinct from q.right_at::int;
  v_pts := q.points + case when v_ok then 5 else 0 end;
  if v_pts >= 50 then
    v_pts := v_pts - 50;
    v_tap := true;
    update s1_accounts set bonus = bonus + 1 where id = a.id returning * into a;
  end if;
  update s1_quiz
  set points = v_pts, card = null, kind = null, right_at = null, opts = null, asked_at = null,
      answered = answered + 1, correct = correct + v_ok::int
  where account_id = a.id;
  return (s1_account_json(a) || jsonb_build_object('correct', v_ok, 'right', q.right_at, 'points', v_pts, 'tap', v_tap))::json;
end $$;

revoke execute on function public.s1_quiz_next(text), public.s1_quiz_answer(text, int) from public;
grant execute on function public.s1_quiz_next(text), public.s1_quiz_answer(text, int) to anon, authenticated;

-- ---------------------------------------------------------------- mini-games

-- 2026-12-26: eight mini-games (the Mini-games button beside Challenges). Their points join the Challenges points
-- (s1_quiz.points): every 50 points become 1 pack. The games run in the page, so the database can't check each move.
-- It limits the points instead: a game must be started (s1_mini_start) and last a little while before its score
-- counts (s1_mini_end); each game has a top score; Leader of the Day pays once a day; and mini-games give at most
-- 100 points (2 packs) a day per player. Days follow Beirut time.
create table if not exists public.s1_minigames (
  account_id uuid not null references public.s1_accounts(id) on delete cascade,
  game       text not null,
  started_at timestamptz,                     -- set by s1_mini_start, cleared when the score is saved
  day        date,                            -- the day day_pts and day_plays count
  day_pts    int not null default 0,
  day_plays  int not null default 0,
  plays      int not null default 0,
  best       int not null default 0,
  primary key (account_id, game)
);
alter table public.s1_minigames enable row level security;
revoke all on public.s1_minigames from anon, authenticated;

-- top score and shortest believable game, in seconds, per game
create or replace function public.s1_mini_rule(p_game text, out max_pts int, out min_secs int)
language sql immutable as $$
  select r.m, r.s from (values ('daily', 12, 3), ('catch', 60, 10), ('tree', 28, 8), ('peek', 50, 8),
                               ('duel', 25, 6), ('morse', 30, 10), ('sort', 30, 10), ('trail', 25, 10)) r(g, m, s)
  where r.g = p_game
$$;

-- A game begins. Also says how many points are saved, how many mini-game points today, and if today's Leader of the Day is played.
create or replace function public.s1_mini_start(p_token text, p_game text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_me    uuid := s1_account_by_token(p_token);
  v_day   date := (now() at time zone 'Asia/Beirut')::date;
  v_pts   int;
  v_today int;
begin
  if v_me is null then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  if (select max_pts from s1_mini_rule(p_game)) is null then
    return json_build_object('ok', false, 'error', 'BAD_GAME');
  end if;
  insert into s1_minigames (account_id, game) values (v_me, p_game) on conflict (account_id, game) do nothing;
  update s1_minigames
  set started_at = now(),
      day_pts   = case when day = v_day then day_pts else 0 end,
      day_plays = case when day = v_day then day_plays else 0 end,
      day = v_day
  where account_id = v_me and game = p_game;
  insert into s1_quiz (account_id) values (v_me) on conflict (account_id) do nothing;
  select points into v_pts from s1_quiz where account_id = v_me;
  select coalesce(sum(day_pts), 0) into v_today from s1_minigames where account_id = v_me and day = v_day;
  return json_build_object('ok', true, 'points', v_pts, 'today', v_today, 'cap', 100,
    'daily_done', exists (select 1 from s1_minigames where account_id = v_me and game = 'daily' and day = v_day and day_plays > 0));
end $$;

-- A game ends with p_points. Saves what the limits allow and turns every 50 points into a pack.
create or replace function public.s1_mini_end(p_token text, p_game text, p_points int)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a       s1_accounts%rowtype;
  g       s1_minigames%rowtype;
  v_day   date := (now() at time zone 'Asia/Beirut')::date;
  v_max   int;
  v_min   int;
  v_today int;
  v_give  int;
  v_pts   int;
  v_packs int := 0;
  v_note  text;
begin
  select * into a from s1_accounts where id = s1_account_by_token(p_token) for update;
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  select r.max_pts, r.min_secs into v_max, v_min from s1_mini_rule(p_game) r;
  if v_max is null then
    return json_build_object('ok', false, 'error', 'BAD_GAME');
  end if;
  select * into g from s1_minigames where account_id = a.id and game = p_game for update;
  if not found or g.started_at is null then
    return json_build_object('ok', false, 'error', 'NOT_STARTED');
  end if;
  if g.started_at > now() - make_interval(secs => v_min) then
    return json_build_object('ok', false, 'error', 'TOO_FAST');
  end if;
  if g.day is distinct from v_day then
    g.day_pts := 0; g.day_plays := 0;
  end if;
  select coalesce(sum(day_pts), 0) into v_today from s1_minigames where account_id = a.id and day = v_day and game <> p_game;
  v_today := v_today + g.day_pts;
  v_give := greatest(0, least(coalesce(p_points, 0), v_max));
  if p_game = 'daily' and g.day_plays > 0 then
    v_give := 0; v_note := 'DAILY_DONE';
  elsif v_today + v_give > 100 then
    v_give := greatest(0, 100 - v_today); v_note := 'DAY_CAP';
  end if;
  insert into s1_quiz (account_id) values (a.id) on conflict (account_id) do nothing;
  select points + v_give into v_pts from s1_quiz where account_id = a.id for update;
  v_packs := v_pts / 50;
  v_pts := v_pts % 50;
  if v_packs > 0 then
    update s1_accounts set bonus = bonus + v_packs where id = a.id returning * into a;
  end if;
  update s1_quiz set points = v_pts where account_id = a.id;
  update s1_minigames
  set started_at = null, day = v_day, day_pts = g.day_pts + v_give, day_plays = g.day_plays + 1,
      plays = plays + 1, best = greatest(best, least(greatest(coalesce(p_points, 0), 0), v_max))
  where account_id = a.id and game = p_game;
  return (s1_account_json(a) || jsonb_build_object('given', v_give, 'points', v_pts, 'packs', v_packs,
    'today', v_today + v_give, 'cap', 100, 'note', v_note))::json;
end $$;

revoke execute on function public.s1_mini_start(text, text), public.s1_mini_end(text, text, int) from public;
grant execute on function public.s1_mini_start(text, text), public.s1_mini_end(text, text, int) to anon, authenticated;
