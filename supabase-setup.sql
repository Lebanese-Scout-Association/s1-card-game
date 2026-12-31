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

-- ---------------------------------------------------------------- Leader Battles

-- Two players, 4 leaders each, everybody fights at the same time for 90 seconds.
-- The database is the referee: it works out every attack, Ultimate, cooldown and HP itself. The page only sends
-- "use this leader's Ultimate" or "attack that rival" and draws what it is told.
-- No packs, points or prizes: a battle only changes the wins, losses and draws.

-- Battle data of the cards. These are invented game values, they say nothing about the real leaders.
-- Name, role and rarity stay in s1_card_info and s1_cards. A card without a row here gets standard values (s1_bt_card).
create table if not exists public.s1_bt_cards (
  id  int primary key,
  str int not null check (str between 1 and 100),
  agi int not null check (agi between 1 and 100),
  int int not null check (int between 1 and 100),
  ult text not null,                          -- name of the Ultimate
  fx  jsonb not null                          -- what it does: [["strike", 2400], ...] (HP in hundredths, the rest in points or %)
);
insert into public.s1_bt_cards (id, str, agi, int, ult, fx) values
  (1, 69, 68, 29, 'Campfire Charge', '[["strike",662],["agip",20]]'),
  (2, 44, 78, 43, 'Pack Howl', '[["agip",24],["storm",466]]'),
  (3, 57, 53, 56, 'Big Dam', '[["iron",14],["camp",629]]'),
  (4, 32, 70, 63, 'Jungle Dash', '[["agip",26],["bolt",819]]'),
  (5, 70, 62, 33, 'Night Hike', '[["strike",601],["weak",9]]'),
  (6, 80, 43, 42, 'Timber Hitch', '[["strike",709],["shield",1281]]'),
  (7, 82, 43, 40, 'Summit Push', '[["strp",30],["strike",796]]'),
  (8, 27, 70, 68, 'Trail Signs', '[["mark",24],["bolt",698]]'),
  (9, 70, 29, 67, 'Watchtower', '[["iron",15],["mark",23]]'),
  (10, 58, 57, 51, 'Morning Flag', '[["allp",19]]'),
  (11, 44, 81, 40, 'Quick Knot', '[["drain",1358],["agip",22]]'),
  (12, 40, 39, 86, 'Perfect Paperwork', '[["intp",36],["wind",678]]'),
  (13, 70, 63, 32, 'Grand Howl', '[["strp",28],["storm",443]]'),
  (14, 67, 69, 29, 'Compass Strike', '[["crit",472],["agip",19]]'),
  (15, 64, 35, 66, 'Roll Call', '[["intp",36],["allp",6]]'),
  (16, 56, 54, 57, 'Right Hand', '[["allp",9],["shield",1277]]'),
  (17, 42, 39, 85, 'Master Plan', '[["intp",47]]'),
  (18, 39, 85, 42, 'Council Rock', '[["camp",739],["agip",23]]'),
  (19, 83, 42, 40, 'Log Lift', '[["strp",31],["crit",629]]'),
  (20, 30, 67, 68, 'River Splash', '[["storm",526],["camp",880]]'),
  (21, 86, 36, 44, 'Long Road', '[["strike",638],["camp",639]]'),
  (22, 54, 59, 54, 'Southern Wind', '[["allp",10],["storm",426]]'),
  (23, 67, 30, 70, 'Second in Command', '[["allp",10],["iron",16]]'),
  (24, 42, 39, 86, 'Training Day', '[["allp",9],["strp",26]]'),
  (25, 40, 41, 86, 'Signed and Stamped', '[["weak",7],["intp",33]]'),
  (26, 32, 66, 69, 'Fast Files', '[["intp",40],["agip",17]]'),
  (27, 46, 38, 83, 'Balanced Budget', '[["drain",1339],["wind",969]]'),
  (28, 29, 71, 67, 'Camera Flash', '[["weak",10],["bolt",672]]'),
  (29, 58, 55, 54, 'Lodge Walls', '[["shield",870],["camp",482]]'),
  (30, 41, 87, 39, 'Paw Storm', '[["storm",416],["crit",533]]'),
  (31, 64, 70, 33, 'Patrol Call', '[["allp",9],["strike",645]]'),
  (32, 83, 44, 40, 'Ridge Runner', '[["strp",30],["agip",24]]'),
  (33, 58, 55, 54, 'Sea Castle', '[["iron",29]]'),
  (34, 69, 33, 65, 'Rally the Group', '[["strp",26],["iron",15]]'),
  (35, 56, 55, 56, 'Harbour Light', '[["wind",843],["mark",20]]'),
  (36, 43, 79, 45, 'Drum Roll', '[["drain",1426],["storm",442]]'),
  (37, 33, 67, 67, 'Open Tent', '[["camp",755],["mark",25]]'),
  (38, 44, 39, 83, 'Order of the Day', '[["intp",34],["iron",10]]'),
  (39, 67, 34, 64, 'Checklist', '[["intp",37],["strike",492]]'),
  (40, 52, 58, 56, 'Wolf Circle', '[["shield",1426],["agip",24]]'),
  (41, 40, 83, 42, 'Quick Paws', '[["agip",50]]'),
  (42, 33, 65, 68, 'Guiding Star', '[["mark",16],["intp",35]]'),
  (43, 54, 56, 55, 'First Aid Kit', '[["wind",2090]]'),
  (44, 84, 42, 39, 'Tent Hammer', '[["strike",677],["mark",22]]'),
  (45, 70, 67, 28, 'Rope Swing', '[["crit",461],["bolt",580]]'),
  (46, 71, 29, 66, 'Mountain Rescue', '[["wind",1013],["iron",16]]'),
  (47, 39, 84, 42, 'Night Owl', '[["weak",11],["agip",22]]'),
  (48, 84, 42, 40, 'Heavy Backpack', '[["weak",10],["strp",26]]'),
  (49, 69, 66, 30, 'River Crossing', '[["bolt",668],["storm",415]]'),
  (50, 53, 52, 60, 'Shared Water', '[["wind",990],["agip",22]]'),
  (51, 67, 34, 66, 'Steady Hands', '[["shield",1547],["wind",1194]]'),
  (52, 43, 43, 80, 'Fine Print', '[["weak",19]]'),
  (53, 32, 69, 64, 'Red Pen', '[["mark",23],["drain",1311]]'),
  (54, 40, 39, 86, 'Filing Storm', '[["storm",281],["intp",35]]'),
  (55, 55, 55, 56, 'Sharing Circle', '[["camp",1500]]'),
  (56, 80, 41, 44, 'Tail Slap', '[["strike",688],["iron",15]]'),
  (57, 46, 80, 39, 'Busy Beavers', '[["agip",24],["allp",10]]'),
  (58, 65, 64, 37, 'Red Flower', '[["drain",1151],["strp",23]]'),
  (59, 80, 45, 40, 'Bear Hug', '[["strp",28],["wind",1017]]'),
  (60, 30, 66, 69, 'Story Time', '[["camp",650],["weak",10]]'),
  (61, 43, 82, 40, 'Pounce', '[["crit",1102]]'),
  (62, 28, 67, 71, 'Lantern Walk', '[["shield",777],["intp",32]]'),
  (63, 82, 41, 43, 'Flagpole Stand', '[["strp",76]]'),
  (64, 69, 63, 33, 'Tug of War', '[["drain",1246],["strike",646]]'),
  (65, 68, 33, 65, 'Rope Bridge', '[["shield",1275],["mark",23]]'),
  (66, 84, 44, 38, 'Mountain Stride', '[["strike",1210]]'),
  (67, 56, 58, 54, 'United Patrols', '[["allp",10],["camp",723]]'),
  (68, 69, 36, 63, 'Steady Course', '[["allp",10],["wind",1044]]'),
  (69, 45, 42, 81, 'Official Seal', '[["shield",1071],["weak",9]]'),
  (70, 32, 69, 67, 'Sharp Schedule', '[["intp",37],["bolt",478]]'),
  (71, 41, 41, 86, 'Emergency Fund', '[["shield",1393],["drain",1487]]'),
  (72, 28, 71, 69, 'Breaking News', '[["mark",49]]'),
  (73, 42, 83, 43, 'Viral Post', '[["storm",392],["mark",22]]'),
  (74, 56, 56, 56, 'Lead by Example', '[["strp",17],["intp",34]]'),
  (75, 72, 29, 67, 'Team Exercise', '[["allp",10],["drain",1378]]'),
  (76, 61, 53, 54, 'Safe Lodge', '[["iron",14],["shield",1155]]'),
  (77, 44, 84, 40, 'Call of the Pack', '[["storm",364],["shield",1098]]'),
  (78, 66, 67, 35, 'Scout Salute', '[["allp",9],["crit",536]]'),
  (79, 83, 41, 44, 'Camp Builder', '[["strp",27],["camp",716]]'),
  (80, 70, 69, 29, 'Open Road', '[["agip",19],["iron",14]]'),
  (81, 42, 85, 41, 'Fast Track', '[["bolt",608],["strp",24]]'),
  (82, 35, 67, 66, 'Grand Fanfare', '[["storm",968]]'),
  (83, 43, 84, 41, 'City Lights', '[["bolt",998]]'),
  (84, 60, 52, 56, 'Harvest Sun', '[["camp",711],["bolt",684]]'),
  (85, 70, 32, 66, 'Roots of the Cedar', '[["iron",15],["drain",1289]]'),
  (86, 56, 57, 56, 'First Flame', '[["drain",2603]]'),
  (87, 64, 36, 69, 'Golden Era', '[["allp",8],["mark",21]]'),
  (88, 34, 67, 68, 'Golden Star', '[["crit",585],["mark",25]]'),
  (89, 45, 79, 43, 'Marching Beat', '[["agip",20],["mark",21]]'),
  (90, 69, 63, 35, 'Rambler''s Path', '[["bolt",551],["wind",798]]'),
  (91, 54, 57, 58, 'Old Campfire', '[["camp",601],["drain",1159]]'),
  (92, 69, 32, 68, 'Torch Bearer', '[["crit",561],["camp",732]]'),
  (93, 58, 53, 56, 'Perfect Pack', '[["storm",434],["iron",16]]'),
  (94, 85, 44, 38, 'Green Shield', '[["shield",1243],["strp",26]]'),
  (95, 45, 77, 43, 'Monkey Leap', '[["crit",532],["weak",10]]')
on conflict (id) do update set str = excluded.str, agi = excluded.agi, int = excluded.int, ult = excluded.ult, fx = excluded.fx;

create table if not exists public.s1_bt_rooms (
  id         bigint generated always as identity primary key,
  code       text not null,
  private    boolean not null default false,
  status     text not null default 'waiting' check (status in ('waiting', 'picking', 'live', 'over', 'cancelled')),
  a_id       uuid not null references public.s1_accounts(id) on delete cascade,
  b_id       uuid references public.s1_accounts(id) on delete cascade,
  a_team     int[],
  b_team     int[],
  a_key      text not null default replace(gen_random_uuid()::text, '-', ''),   -- secret names of the live channels, one per player
  b_key      text not null default replace(gen_random_uuid()::text, '-', ''),
  a_seen     timestamptz not null default clock_timestamp(),
  b_seen     timestamptz,
  deadline   timestamptz,                     -- choosing cards ends
  start_at   timestamptz,
  ver        int not null default 0,          -- goes up with every change of the battle
  t0         int not null default 0,          -- the battle as it was at this millisecond ...
  st         int[],                           -- ... (see s1_bt_run)
  fut        jsonb,                           -- what happens from there on if nobody does anything
  end_ms     int,                             -- and when that ends
  log        jsonb not null default '[]',     -- the Ultimates used so far
  winner     smallint,                        -- 0 player a, 1 player b, 2 draw
  reason     text,
  next_id    bigint,                          -- the rematch
  created_at timestamptz not null default now(),
  ended_at   timestamptz
);
create index if not exists s1_bt_rooms_a on public.s1_bt_rooms (a_id, status);
create index if not exists s1_bt_rooms_b on public.s1_bt_rooms (b_id, status);
create index if not exists s1_bt_rooms_s on public.s1_bt_rooms (status, created_at);

create table if not exists public.s1_bt_stats (
  account_id uuid primary key references public.s1_accounts(id) on delete cascade,
  wins       int not null default 0,
  losses     int not null default 0,
  draws      int not null default 0
);
alter table public.s1_accounts add column if not exists pic int;   -- profile picture: one of the player's own cards

alter table public.s1_bt_cards enable row level security;
alter table public.s1_bt_rooms enable row level security;
alter table public.s1_bt_stats enable row level security;
revoke all on public.s1_bt_cards, public.s1_bt_rooms, public.s1_bt_stats from anon, authenticated;

create or replace function public.s1_bt_card(p_id int)
returns public.s1_bt_cards language sql stable security definer set search_path = public as $$
  select c from s1_bt_cards c where c.id = p_id
  union all
  select row(p_id, 45 + p_id * 7 % 21, 45 + p_id * 11 % 21, 75 - p_id * 7 % 21, 'Scout Spirit', '[["strike", 700], ["wind", 970]]'::jsonb)::s1_bt_cards
  where not exists (select 1 from s1_bt_cards where id = p_id);
$$;

-- The state of a battle is one list of 210 whole numbers.
-- Leader l (0-3 player a, 4-7 player b) starts at l*25+1: +0 HP (hundredths), +1 next attack, +2 dodge counter, +3 Ultimate ready at,
-- +4 shield, +5 shield until, +6 STR, +7 AGI, +8 INT, +9 his Ultimate works until, +10 STR, +11 AGI, +12 INT it adds for his own side,
-- +13 protection %, +14 points taken off the rivals, +15 extra damage % for the rivals, +16 parts left, +17 next part at,
-- +18 damage per part, +19 to whom, +20 healing per part, +21 out at, +22 damage done, +23 HP healed, +24 Ultimates used.
-- Side s starts at 201+s*5: +0 rival under attack, +1 next Ultimate allowed at, +2 leaders left, +3 waiting tap (leader 1-4), +4 its luck.

-- Stats of one moment, boosts included: 24 numbers for the leaders, then protection and extra damage of both sides.
create or replace function public.s1_bt_now(s int[], t int)
returns int[] language plpgsql immutable set search_path = public as $$
declare
  g int[] := array[0,0,0,0,0, 0,0,0,0,0]; r int[] := array_fill(0, array[28]);
  l int; o int; a int; b int; k int;
begin
  for l in 0..7 loop
    o := l * 25 + 1;
    continue when s[o+9] <= t;
    a := (l / 4) * 5; b := 5 - a;
    g[a+1] := g[a+1] + s[o+10]; g[a+2] := g[a+2] + s[o+11]; g[a+3] := g[a+3] + s[o+12]; g[a+4] := g[a+4] + s[o+13];
    g[b+1] := g[b+1] - s[o+14]; g[b+2] := g[b+2] - s[o+14]; g[b+3] := g[b+3] - s[o+14]; g[b+5] := g[b+5] + s[o+15];
  end loop;
  for l in 0..7 loop
    for k in 1..3 loop
      r[l*3+k] := greatest(1, least(150, s[l*25+6+k] + g[(l/4)*5+k]));
    end loop;
  end loop;
  r[25] := least(75, g[4]); r[26] := g[5]; r[27] := least(75, g[9]); r[28] := g[10];
  return r;
end $$;

-- Damage and healing of one moment are applied together, so nobody has an advantage. Then: who is out, and who is attacked next?
create or replace function public.s1_bt_settle(inout s int[], t int, d int[], h int[], inout ev text)
language plpgsql immutable set search_path = public as $$
declare l int; o int; x int; b int; j int; e int; v_out boolean := false;
begin
  for l in 0..7 loop
    o := l * 25 + 1;
    continue when s[o] <= 0;
    s[o] := greatest(0, s[o] - d[l+1]);
    if s[o] > 0 then
      s[o] := least(10000, s[o] + h[l+1]);
    else
      s[o+21] := t; v_out := true;
      x := 201 + (l/4) * 5;
      s[x+2] := s[x+2] - 1;
      if s[x+3] = l % 4 + 1 then s[x+3] := 0; end if;
      ev := ev || ',[' || t || ',"o",' || l || ']';
    end if;
  end loop;
  if v_out then
    for x in 0..1 loop
      e := (1 - x) * 4;
      continue when s[(e + s[201+x*5]) * 25 + 1] > 0;
      b := -1;
      for j in 0..3 loop
        if s[(e+j)*25+1] > 0 and (b < 0 or s[(e+j)*25+1] < s[(e+b)*25+1]) then b := j; end if;
      end loop;
      if b >= 0 then s[201+x*5] := b; end if;
    end loop;
  end if;
end $$;

-- Leader l uses his Ultimate at moment t. p_luck (0-99) only matters for "crit".
create or replace function public.s1_bt_ult(inout s int[], l int, t int, p_card int, p_luck int, inout ev text)
language plpgsql stable set search_path = public as $$
declare
  o int := l * 25 + 1; a int := l / 4; w int := 201 + a * 5; e int := (1 - a) * 4; g int[] := s1_bt_now(s, t);
  v_prot int := g[27 - a*2]; v_more int := g[28 - a*2];
  v_pow int := 25 + 150 * g[l*3+3] / 100;
  d int[] := array[0,0,0,0,0,0,0,0]; h int[] := array[0,0,0,0,0,0,0,0];
  r text := ''; f jsonb; k text; x int; y int; j int; q int; b int; n int; v_hit boolean; v_goal int := e + s[w];
begin
  s[o+3] := t + 30000; s[w+1] := t + 2000; s[o+24] := s[o+24] + 1; s[o+9] := t + 10000;
  for j in 10..20 loop s[o+j] := 0; end loop;
  for f in select v from jsonb_array_elements((s1_bt_card(p_card)).fx) with ordinality z(v, i) order by i loop
    k := f ->> 0;
    x := (f ->> 1)::int * v_pow / 100;
    if k in ('strike', 'bolt', 'crit', 'storm') then
      if k = 'strike' then x := x * (50 + g[l*3+1]) / 100;
      elsif k = 'bolt' then x := x * (50 + g[l*3+2]) / 100;
      elsif k = 'crit' and p_luck < 50 then x := x * 2;
      end if;
      for j in 0..3 loop
        q := case when k = 'storm' then e + j else v_goal end;
        exit when k <> 'storm' and j > 0;
        b := q * 25 + 1;
        continue when s[b] <= 0;
        y := x; n := 0;
        if k <> 'bolt' then y := y * (100 - v_prot) / 100; end if;     -- lightning goes through protection and shields
        y := y * (100 + v_more) / 100;
        if k <> 'bolt' and s[b+5] > t and s[b+4] > 0 then
          n := least(s[b+4], y); s[b+4] := s[b+4] - n; y := y - n;
        end if;
        d[q+1] := d[q+1] + y; s[o+22] := s[o+22] + y;
        r := r || ',["x",' || q || ',' || y || ',' || n || ']';
      end loop;
      if k = 'crit' then r := r || ',["k",' || (p_luck < 50)::int || ']'; end if;
    elsif k = 'drain' then s[o+16] := 5; s[o+17] := t + 2000; s[o+18] := x / 5; s[o+19] := v_goal;
    elsif k = 'camp'  then s[o+16] := 5; s[o+17] := t + 2000; s[o+20] := x / 5;
    elsif k = 'iron'  then s[o+13] := x;
    elsif k = 'shield' then
      q := a * 4 + s[201 + (1-a)*5]; b := q * 25 + 1;                  -- the leader who is under attack
      if s[b+5] <= t then s[b+4] := 0; end if;
      s[b+4] := greatest(s[b+4], x); s[b+5] := t + 10000;
      r := r || ',["s",' || q || ',' || x || ']';
    elsif k = 'wind' then
      b := -1;
      for j in a*4 .. a*4+3 loop
        if s[j*25+1] > 0 and (b < 0 or s[j*25+1] < s[b*25+1]) then b := j; end if;
      end loop;
      y := least(x, 10000 - s[b*25+1]);
      h[b+1] := h[b+1] + y; s[o+23] := s[o+23] + y;
      r := r || ',["c",' || b || ',' || y || ']';
    elsif k = 'strp' then s[o+10] := s[o+10] + x;
    elsif k = 'agip' then s[o+11] := s[o+11] + x;
    elsif k = 'intp' then s[o+12] := s[o+12] + x;
    elsif k = 'allp' then s[o+10] := s[o+10] + x; s[o+11] := s[o+11] + x; s[o+12] := s[o+12] + x;
    elsif k = 'weak' then s[o+14] := x;
    elsif k = 'mark' then s[o+15] := x;
    end if;
  end loop;
  ev := ev || ',[' || t || ',"u",' || l || ',' || v_goal || ',[' || substr(r, 2) || ']]';
  select z.s, z.ev into s, ev from s1_bt_settle(s, t, d, h, ev) z;
end $$;

-- Plays the battle forward up to moment p_to. No clock in here: the same start always gives the same battle.
-- p_end = moment the battle was decided, or p_to.
create or replace function public.s1_bt_run(inout s int[], p_to int, p_cards int[], out ev text, out p_end int)
language plpgsql stable set search_path = public as $$
declare
  t int; l int; o int; a int; w int; j int; q int; b int; x int; n int; g int[]; d int[]; h int[]; v_key bigint; v_last bigint;
begin
  ev := ''; p_to := least(p_to, 90000); p_end := p_to;
  loop
    if s[203] = 0 or s[208] = 0 then return; end if;
    t := 1000000000;
    for l in 0..7 loop
      o := l * 25 + 1;
      if s[o] > 0 and s[o+1] < t then t := s[o+1]; end if;
      if s[o+16] > 0 and s[o+17] < t then t := s[o+17]; end if;
    end loop;
    for a in 0..1 loop
      w := 201 + a * 5;
      if s[w+3] > 0 then t := least(t, greatest(s[w+1], s[(a*4 + s[w+3] - 1) * 25 + 4])); end if;
    end loop;
    if t > p_to then p_end := p_to; return; end if;
    p_end := t;
    g := s1_bt_now(s, t);
    d := array[0,0,0,0,0,0,0,0]; h := array[0,0,0,0,0,0,0,0];
    for l in 0..7 loop
      o := l * 25 + 1; a := l / 4; w := 201 + a * 5;
      if s[o+16] > 0 and s[o+17] = t then                              -- damage or healing that works bit by bit
        s[o+16] := s[o+16] - 1; s[o+17] := t + 2000;
        if s[o+18] > 0 and s[s[o+19]*25+1] > 0 then
          q := s[o+19]; b := q * 25 + 1;
          x := s[o+18] * (100 - g[27-a*2]) / 100 * (100 + g[28-a*2]) / 100; n := 0;
          if s[b+5] > t and s[b+4] > 0 then n := least(s[b+4], x); s[b+4] := s[b+4] - n; x := x - n; end if;
          d[q+1] := d[q+1] + x; s[o+22] := s[o+22] + x;
          ev := ev || ',[' || t || ',"d",' || l || ',' || q || ',' || x || ',' || n || ']';
        end if;
        if s[o+20] > 0 then
          for j in a*4 .. a*4+3 loop
            if s[j*25+1] > 0 then
              x := least(s[o+20], 10000 - s[j*25+1]);
              if x > 0 then
                h[j+1] := h[j+1] + x; s[o+23] := s[o+23] + x;
                ev := ev || ',[' || t || ',"c",' || l || ',' || j || ',' || x || ']';
              end if;
            end if;
          end loop;
        end if;
      end if;
      if s[o] > 0 and s[o+1] = t then                                  -- basic attack
        q := (1 - a) * 4 + s[w]; b := q * 25 + 1;
        s[o+1] := t + 6500 - 22 * g[l*3+2];
        s[b+2] := s[b+2] + g[q*3+2];
        if s[b+2] >= 320 then
          s[b+2] := s[b+2] - 320;
          ev := ev || ',[' || t || ',"m",' || l || ',' || q || ']';
        else
          x := (340 + 5 * g[l*3+1]) * (100 + 50 * (4 - s[w+2])) / 100;  -- the fewer are left, the harder they fight
          x := x * (100 - g[27-a*2]) / 100 * (100 + g[28-a*2]) / 100; n := 0;
          if s[b+5] > t and s[b+4] > 0 then n := least(s[b+4], x); s[b+4] := s[b+4] - n; x := x - n; end if;
          d[q+1] := d[q+1] + x; s[o+22] := s[o+22] + x;
          ev := ev || ',[' || t || ',"h",' || l || ',' || q || ',' || x || ',' || n || ']';
        end if;
      end if;
    end loop;
    select z.s, z.ev into s, ev from s1_bt_settle(s, t, d, h, ev) z;
    for a in 0..1 loop                                                 -- a tap that came a little early
      w := 201 + a * 5;
      if s[w+3] > 0 and s[203] > 0 and s[208] > 0 then
        l := a * 4 + s[w+3] - 1;
        if greatest(s[w+1], s[l*25+4]) <= t then
          s[w+3] := 0;
          select z.s, z.ev into s, ev from s1_bt_ult(s, l, t, p_cards[l+1], s[w+4], ev) z;
        end if;
      end if;
    end loop;
  end loop;
end $$;

create or replace function public.s1_bt_init(p_cards int[])
returns int[] language plpgsql stable security definer set search_path = public as $$
declare s int[] := array_fill(0, array[210]); c s1_bt_cards; l int; o int;
begin
  for l in 0..7 loop
    c := s1_bt_card(p_cards[l+1]); o := l * 25 + 1;
    s[o] := 10000; s[o+1] := (6500 - 22 * c.agi) / 2 + l % 4 * 150;
    s[o+6] := c.str; s[o+7] := c.agi; s[o+8] := c.int;
  end loop;
  s[203] := 4; s[208] := 4;
  return s;
end $$;

-- HP as shown on the screen, all four leaders together. The result goes by these numbers.
create or replace function public.s1_bt_hp(s int[], a int)
returns int language sql immutable set search_path = public as $$
  select sum((s[(a*4+j)*25+1] + 99) / 100)::int from generate_series(0, 3) j;
$$;
create or replace function public.s1_bt_won(s int[])
returns int language sql immutable set search_path = public as $$
  select case when s[203] = 0 and s[208] = 0 then 2 when s[203] = 0 then 1 when s[208] = 0 then 0
              when s1_bt_hp(s, 0) > s1_bt_hp(s, 1) then 0 when s1_bt_hp(s, 1) > s1_bt_hp(s, 0) then 1 else 2 end;
$$;

-- What a player owns, as card numbers.
create or replace function public.s1_bt_owned(p_id uuid)
returns int[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(c.id order by c.id), '{}') from s1_accounts a join s1_cards c
    on s1_int(a.state -> 'owned' -> c.id::text) > 0 where a.id = p_id;
$$;

create or replace function public.s1_bt_player(p_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('name', a.username,
    'pic', case when s1_int(a.state -> 'owned' -> a.pic::text) > 0 then a.pic end,
    'wins', coalesce(t.wins, 0), 'losses', coalesce(t.losses, 0), 'draws', coalesce(t.draws, 0))
  from s1_accounts a left join s1_bt_stats t on t.account_id = a.id where a.id = p_id;
$$;

-- Everything one player may see of a room.
create or replace function public.s1_bt_json(r public.s1_bt_rooms, p_me uuid, p_ver int default -1)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  me int := case when p_me = r.a_id then 0 else 1 end; v_now timestamptz := clock_timestamp(); j jsonb;
begin
  j := jsonb_build_object('ok', true, 'room', r.id, 'status', r.status, 'me', me, 'ver', r.ver,
    'away', coalesce(case when me = 0 then r.b_seen else r.a_seen end < v_now - interval '12 seconds', false),
    'now', case when r.start_at is not null then (extract(epoch from v_now - r.start_at) * 1000)::int end);
  if r.status = 'live' and p_ver = r.ver then
    return j;                                                          -- nothing new since the page last asked
  end if;
  j := j || jsonb_build_object('code', r.code, 'private', r.private,
    'key', case when me = 0 then r.a_key else r.b_key end,
    'a', s1_bt_player(r.a_id), 'b', s1_bt_player(r.b_id), 'reason', r.reason, 'winner', r.winner, 'next', r.next_id);
  if r.status = 'picking' then
    j := j || jsonb_build_object('left', greatest(0, extract(epoch from r.deadline - v_now))::int,
      'mine', case when me = 0 then r.a_team else r.b_team end,
      'theirs', (case when me = 0 then r.b_team else r.a_team end) is not null);   -- only that they are ready, not whom they chose
  elsif r.st is not null then
    j := j || jsonb_build_object('teams', jsonb_build_array(r.a_team, r.b_team), 't0', r.t0, 'st', to_jsonb(r.st),
      'fut', r.fut, 'end', r.end_ms, 'log', r.log);
  end if;
  return j;
end $$;

-- Tell both pages at once. The page also asks by itself every few seconds, so a lost message does no harm.
create or replace function public.s1_bt_push(r public.s1_bt_rooms)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform realtime.send(s1_bt_json(r, r.a_id), 'bt', 's1-bt-' || r.a_key, false);
  if r.b_id is not null then
    perform realtime.send(s1_bt_json(r, r.b_id), 'bt', 's1-bt-' || r.b_key, false);
  end if;
exception when others then null;
end $$;

-- Closes a battle and counts it, once.
create or replace function public.s1_bt_finish(r public.s1_bt_rooms, p_winner int, p_reason text)
returns public.s1_bt_rooms language plpgsql security definer set search_path = public as $$
begin
  update s1_bt_rooms set status = 'over', winner = p_winner, reason = p_reason, ended_at = clock_timestamp(), ver = r.ver + 1,
    st = r.st, t0 = r.t0, fut = '[]', end_ms = r.t0
  where id = r.id and status = 'live' returning * into r;
  if found then
    insert into s1_bt_stats as t (account_id, wins, losses, draws)
    select z.id, (z.side = p_winner)::int, (p_winner = 1 - z.side)::int, (p_winner = 2)::int
    from (values (r.a_id, 0), (r.b_id, 1)) z(id, side) order by z.id
    on conflict (account_id) do update set wins = t.wins + excluded.wins, losses = t.losses + excluded.losses, draws = t.draws + excluded.draws;
    perform s1_bt_push(r);
  end if;
  return r;
end $$;

-- Works out what happens from now on if nobody does anything.
create or replace function public.s1_bt_plan(r public.s1_bt_rooms)
returns public.s1_bt_rooms language plpgsql security definer set search_path = public as $$
declare v_ev text; v_end int; v_st int[];
begin
  select z.s, z.ev, z.p_end into v_st, v_ev, v_end from s1_bt_run(r.st, 90000, r.a_team || r.b_team) z;
  update s1_bt_rooms set st = r.st, t0 = r.t0, log = r.log, ver = r.ver + 1, end_ms = v_end, fut = ('[' || substr(v_ev, 2) || ']')::jsonb
  where id = r.id returning * into r;
  return r;
end $$;

create or replace function public.s1_bt_begin(r public.s1_bt_rooms)
returns public.s1_bt_rooms language plpgsql security definer set search_path = public as $$
begin
  update s1_bt_rooms set status = 'live', start_at = clock_timestamp() + interval '5 seconds', deadline = null where id = r.id returning * into r;
  r.st := s1_bt_init(r.a_team || r.b_team); r.t0 := 0;
  r := s1_bt_plan(r);
  perform s1_bt_push(r);
  return r;
end $$;

-- Every call goes through here: locks the room and brings it up to date (choosing time over, battle over).
create or replace function public.s1_bt_enter(p_me uuid, p_room bigint, p_seen boolean default true)
returns public.s1_bt_rooms language plpgsql security definer set search_path = public as $$
declare r s1_bt_rooms; v_now timestamptz; t int; c int[]; v_ev text; v_st int[];
begin
  select * into r from s1_bt_rooms where id = p_room and (p_me is null or p_me in (a_id, b_id)) for update;
  if not found or r.status in ('over', 'cancelled') then return r; end if;
  v_now := clock_timestamp();                                          -- after the lock, so time never runs backwards
  if p_seen and p_me = r.a_id and r.a_seen < v_now - interval '2 seconds' then
    update s1_bt_rooms set a_seen = v_now where id = r.id returning * into r;
  elsif p_seen and p_me = r.b_id and coalesce(r.b_seen, '-infinity') < v_now - interval '2 seconds' then
    update s1_bt_rooms set b_seen = v_now where id = r.id returning * into r;
  end if;
  if r.status = 'picking' and v_now > r.deadline + interval '2 seconds' then
    -- time is up: whoever is still here gets 4 of their own cards
    if (r.a_team is null and r.a_seen < v_now - interval '15 seconds') or (r.b_team is null and r.b_seen < v_now - interval '15 seconds') then
      update s1_bt_rooms set status = 'cancelled', reason = 'no_pick', ended_at = v_now, ver = ver + 1 where id = r.id returning * into r;
      perform s1_bt_push(r);
    else
      update s1_bt_rooms set
        a_team = coalesce(r.a_team, (select array_agg(x) from (select x from unnest(s1_bt_owned(r.a_id)) x order by random() limit 4) z)),
        b_team = coalesce(r.b_team, (select array_agg(x) from (select x from unnest(s1_bt_owned(r.b_id)) x order by random() limit 4) z))
      where id = r.id returning * into r;
      if cardinality(r.a_team) = 4 and cardinality(r.b_team) = 4 then
        r := s1_bt_begin(r);
      else
        update s1_bt_rooms set status = 'cancelled', reason = 'no_pick', ended_at = v_now, ver = ver + 1 where id = r.id returning * into r;
        perform s1_bt_push(r);
      end if;
    end if;
  elsif r.status = 'live' then
    t := (extract(epoch from v_now - r.start_at) * 1000)::int;
    if t >= r.end_ms then
      select z.s into v_st from s1_bt_run(r.st, r.end_ms, r.a_team || r.b_team) z;
      r.st := v_st; r.t0 := r.end_ms;
      r := s1_bt_finish(r, s1_bt_won(r.st), case when r.st[203] = 0 or r.st[208] = 0 then 'ko' else 'time' end);
    end if;
  end if;
  return r;
end $$;

-- Battles that both players walked away from still count: they are closed the next time anybody uses the game.
create or replace function public.s1_bt_sweep()
returns void language plpgsql security definer set search_path = public as $$
declare v bigint;
begin
  for v in select id from s1_bt_rooms where status = 'live' and start_at < clock_timestamp() - interval '95 seconds'
           order by id limit 5 for update skip locked loop
    perform s1_bt_enter(null, v, false);
  end loop;
end $$;

create or replace function public.s1_bt_active(p_me uuid)
returns bigint language sql stable security definer set search_path = public as $$
  select id from s1_bt_rooms
  where p_me in (a_id, b_id) and (status in ('picking', 'live') or (status = 'waiting' and created_at > now() - interval '15 minutes'))
  order by id desc limit 1;
$$;

create or replace function public.s1_bt_cards()
returns json language sql stable security definer set search_path = public as $$
  select json_agg(json_build_array(b.id, b.str, b.agi, b.int, b.ult, b.fx) order by b.id) from s1_cards c, s1_bt_card(c.id) b;
$$;

-- Without a room: the battle this player is in, if any, and their own record.
create or replace function public.s1_bt_state(p_token text, p_room bigint default null, p_ver int default -1)
returns json language plpgsql security definer set search_path = public as $$
declare v_me uuid := s1_account_by_token(p_token); r s1_bt_rooms; v bigint;
begin
  if v_me is null then return json_build_object('ok', false, 'error', 'NO_SESSION'); end if;
  if p_room is null then perform s1_bt_sweep(); end if;
  v := coalesce(p_room, s1_bt_active(v_me));
  if v is not null then
    r := s1_bt_enter(v_me, v);
    if r.id is not null and (p_room is not null or r.status not in ('over', 'cancelled')) then return s1_bt_json(r, v_me, p_ver)::json; end if;
  end if;
  return json_build_object('ok', true, 'room', null, 'player', s1_bt_player(v_me));
end $$;

create or replace function public.s1_bt_play(p_token text, p_mode text, p_code text default null, p_room bigint default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := s1_account_by_token(p_token); r s1_bt_rooms; v bigint; v_code text; v_old s1_bt_rooms;
begin
  if v_me is null then return json_build_object('ok', false, 'error', 'NO_SESSION'); end if;
  if cardinality(s1_bt_owned(v_me)) < 4 then return json_build_object('ok', false, 'error', 'NEED_CARDS'); end if;
  if p_mode is null or p_mode not in ('quick', 'create', 'join', 'rematch') then return json_build_object('ok', false, 'error', 'BAD_MODE'); end if;
  perform s1_bt_sweep();
  perform pg_advisory_xact_lock(7311002);    -- one at a time, so two players can't miss each other or take the same seat
  v := s1_bt_active(v_me);
  if v is not null then
    r := s1_bt_enter(v_me, v);
    if r.status in ('picking', 'live') then return s1_bt_json(r, v_me)::json; end if;      -- finish that one first
    update s1_bt_rooms set status = 'cancelled', reason = 'left', ended_at = now() where id = v and status = 'waiting';
  end if;
  delete from s1_bt_rooms where created_at < now() - interval '7 days';

  if p_mode = 'join' then
    select * into r from s1_bt_rooms where code = upper(trim(p_code)) and status = 'waiting' and a_id <> v_me and created_at > now() - interval '15 minutes'
    order by id desc limit 1 for update;
    if not found then return json_build_object('ok', false, 'error', 'NO_ROOM'); end if;
  elsif p_mode = 'quick' then
    select * into r from s1_bt_rooms where status = 'waiting' and not private and a_id <> v_me and a_seen > now() - interval '12 seconds'
    order by id limit 1 for update;
  elsif p_mode = 'rematch' then
    select * into v_old from s1_bt_rooms where id = p_room and v_me in (a_id, b_id) and status in ('over', 'cancelled') and b_id is not null for update;
    if not found then return json_build_object('ok', false, 'error', 'NO_ROOM'); end if;
    select * into r from s1_bt_rooms where id = v_old.next_id and status = 'waiting' and a_id <> v_me for update;
    if not found and v_old.next_id is not null and exists (select 1 from s1_bt_rooms where id = v_old.next_id and a_id <> v_me) then
      return json_build_object('ok', false, 'error', 'THEY_LEFT');
    end if;
  end if;

  if r.id is not null then
    update s1_bt_rooms set b_id = v_me, b_seen = clock_timestamp(), status = 'picking', deadline = clock_timestamp() + interval '60 seconds', ver = ver + 1
    where id = r.id returning * into r;
    perform s1_bt_push(r);
  else
    loop
      select string_agg(substr('ABCDEFGHJKMNPQRSTUVWXYZ', 1 + floor(random() * 23)::int, 1), '') into v_code from generate_series(1, 5);
      exit when not exists (select 1 from s1_bt_rooms where code = v_code and status = 'waiting');
    end loop;
    insert into s1_bt_rooms (code, private, a_id) values (v_code, p_mode <> 'quick', v_me) returning * into r;
    if p_mode = 'rematch' then
      update s1_bt_rooms set next_id = r.id where id = v_old.id returning * into v_old;
      perform s1_bt_push(v_old);
    end if;
  end if;
  return s1_bt_json(r, v_me)::json;
end $$;

-- Lock in 4 different leaders from the player's own collection. After that the team can't be changed.
create or replace function public.s1_bt_pick(p_token text, p_room bigint, p_cards int[])
returns json language plpgsql security definer set search_path = public as $$
declare v_me uuid := s1_account_by_token(p_token); r s1_bt_rooms;
begin
  if v_me is null then return json_build_object('ok', false, 'error', 'NO_SESSION'); end if;
  r := s1_bt_enter(v_me, p_room);
  if r.id is null then return json_build_object('ok', false, 'error', 'NO_ROOM'); end if;
  if r.status <> 'picking' or (case when v_me = r.a_id then r.a_team else r.b_team end) is not null then return s1_bt_json(r, v_me)::json; end if;
  if p_cards is null or array_ndims(p_cards) is distinct from 1 or cardinality(p_cards) <> 4
     or (select count(distinct x) from unnest(p_cards) x) <> 4 or not p_cards <@ s1_bt_owned(v_me) then
    return json_build_object('ok', false, 'error', 'BAD_TEAM');
  end if;
  p_cards := array(select x from unnest(p_cards) with ordinality z(x, i) order by i);
  if v_me = r.a_id then update s1_bt_rooms set a_team = p_cards, ver = ver + 1 where id = r.id returning * into r;
  else update s1_bt_rooms set b_team = p_cards, ver = ver + 1 where id = r.id returning * into r; end if;
  if r.a_team is not null and r.b_team is not null then r := s1_bt_begin(r); else perform s1_bt_push(r); end if;
  return s1_bt_json(r, v_me)::json;
end $$;

-- p_kind 'ult': use the Ultimate of the player's own leader p_slot (0-3). 'aim': attack rival p_slot (0-3).
create or replace function public.s1_bt_act(p_token text, p_room bigint, p_kind text, p_slot int)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := s1_account_by_token(p_token); r s1_bt_rooms; a int; w int; o int; t int; v_wait int; v_ev text := ''; v_st int[]; v_err text;
begin
  if v_me is null then return json_build_object('ok', false, 'error', 'NO_SESSION'); end if;
  if p_slot is null or p_slot not between 0 and 3 or p_kind is null or p_kind not in ('ult', 'aim') then return json_build_object('ok', false, 'error', 'BAD_ACT'); end if;
  r := s1_bt_enter(v_me, p_room);
  if r.id is null then return json_build_object('ok', false, 'error', 'NO_ROOM'); end if;
  if r.status <> 'live' then return s1_bt_json(r, v_me)::json; end if;
  t := (extract(epoch from clock_timestamp() - r.start_at) * 1000)::int;
  if t < 0 then return json_build_object('ok', false, 'error', 'NOT_STARTED'); end if;
  a := case when v_me = r.a_id then 0 else 1 end; w := 201 + a * 5;
  t := greatest(least(t, r.end_ms - 1), r.t0);                         -- s1_bt_enter has already closed a battle that is over
  select z.s into v_st from s1_bt_run(r.st, t, r.a_team || r.b_team) z;
  if p_kind = 'aim' then
    if v_st[((1-a)*4+p_slot)*25+1] <= 0 then v_err := 'OUT';
    elsif v_st[w] = p_slot then return s1_bt_json(r, v_me)::json;
    else v_st[w] := p_slot; end if;
  else
    o := (a*4+p_slot)*25+1;
    v_wait := greatest(v_st[w+1], v_st[o+3]) - t;
    if v_st[o] <= 0 then v_err := 'OUT';
    elsif v_wait > 3000 then v_err := 'NOT_READY';
    elsif v_wait > 0 then v_st[w+3] := p_slot + 1; v_st[w+4] := floor(random() * 100)::int;      -- a little early: kept until it is allowed
    else
      v_st[w+3] := 0;
      select z.s, z.ev into v_st, v_ev from s1_bt_ult(v_st, a*4+p_slot, t, (r.a_team || r.b_team)[a*4+p_slot+1], floor(random() * 100)::int, v_ev) z;
    end if;
  end if;
  if v_err is not null then return (s1_bt_json(r, v_me) || jsonb_build_object('ok', false, 'error', v_err))::json; end if;
  -- the Ultimates that went off since the last change (an early tap), and this one
  r.log := r.log || coalesce((select jsonb_agg(x) from jsonb_array_elements(r.fut) x where x ->> 1 in ('u', 'o') and (x ->> 0)::int <= t), '[]')
        || ('[' || substr(v_ev, 2) || ']')::jsonb;
  r.st := v_st; r.t0 := t;
  r := s1_bt_plan(r);
  if v_st[203] = 0 or v_st[208] = 0 then
    r := s1_bt_finish(r, s1_bt_won(v_st), 'ko');
  else
    perform s1_bt_push(r);
  end if;
  return s1_bt_json(r, v_me)::json;
end $$;

create or replace function public.s1_bt_leave(p_token text, p_room bigint)
returns json language plpgsql security definer set search_path = public as $$
declare v_me uuid := s1_account_by_token(p_token); r s1_bt_rooms; t int; v_st int[];
begin
  if v_me is null then return json_build_object('ok', false, 'error', 'NO_SESSION'); end if;
  r := s1_bt_enter(v_me, p_room);
  if r.id is null then return json_build_object('ok', false, 'error', 'NO_ROOM'); end if;
  if r.status in ('waiting', 'picking') then
    update s1_bt_rooms set status = 'cancelled', reason = 'left', ended_at = now(), ver = ver + 1 where id = r.id returning * into r;
    perform s1_bt_push(r);
  elsif r.status = 'live' then
    t := greatest(r.t0, least((extract(epoch from clock_timestamp() - r.start_at) * 1000)::int, r.end_ms));
    select z.s into v_st from s1_bt_run(r.st, t, r.a_team || r.b_team) z;
    r.st := v_st; r.t0 := t;
    r := s1_bt_finish(r, case when v_me = r.a_id then 1 else 0 end, 'left');
  end if;
  return s1_bt_json(r, v_me)::json;
end $$;

-- Battle leaderboard: most wins first.
create or replace function public.s1_bt_board(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare v_me uuid := s1_account_by_token(p_token);
begin
  if v_me is null then return json_build_object('ok', false, 'error', 'NO_SESSION'); end if;
  perform s1_bt_sweep();
  return json_build_object('ok', true, 'me', s1_bt_player(v_me), 'rows', coalesce((
    select json_agg(x) from (
      select rank() over (order by t.wins desc, t.losses, t.draws desc) as rank, a.username as name, t.wins, t.losses, t.draws,
        case when s1_int(a.state -> 'owned' -> a.pic::text) > 0 then a.pic end as pic, a.id = v_me as mine
      from s1_bt_stats t join s1_accounts a on a.id = t.account_id
      order by t.wins desc, t.losses, t.draws desc, a.username limit 200) x), '[]'::json));
end $$;

-- Profile picture: a leader from the player's own collection, or null for the coloured initial.
create or replace function public.s1_bt_pic(p_token text, p_card int default null)
returns json language plpgsql security definer set search_path = public as $$
declare v_me uuid := s1_account_by_token(p_token);
begin
  if v_me is null then return json_build_object('ok', false, 'error', 'NO_SESSION'); end if;
  if p_card is not null and not p_card = any (s1_bt_owned(v_me)) then return json_build_object('ok', false, 'error', 'NOT_OWNED'); end if;
  update s1_accounts set pic = p_card where id = v_me;
  return json_build_object('ok', true, 'pic', p_card);
end $$;

-- Only the functions the page needs can be called from outside.
do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 's1\_bt\_%' loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
  end loop;
end $$;
grant execute on function public.s1_bt_cards(), public.s1_bt_state(text, bigint, int), public.s1_bt_play(text, text, text, bigint),
  public.s1_bt_pick(text, bigint, int[]), public.s1_bt_act(text, bigint, text, int), public.s1_bt_leave(text, bigint),
  public.s1_bt_board(text), public.s1_bt_pic(text, int) to anon, authenticated;
