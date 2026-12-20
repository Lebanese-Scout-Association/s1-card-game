-- Ace of Leaders: accounts and saved booklets.
-- Run this once in the Supabase SQL Editor (it is safe to run again).
--
-- The game never reads the tables directly. It only calls the five functions below,
-- so usernames, password hashes and other people's booklets stay private.
-- Passwords are stored as bcrypt hashes, never as plain text.

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.s1_accounts (
  id           uuid primary key default gen_random_uuid(),
  username     text not null,
  username_key text not null unique,          -- lower-case copy: "Ali" and "ali" are the same account
  pass_hash    text not null,
  state        jsonb not null default '{}'::jsonb,  -- the booklet: owned cards and packs opened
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

-- Row level security on, with no policies: nobody can touch the tables through the API.
alter table public.s1_accounts enable row level security;
alter table public.s1_sessions enable row level security;
revoke all on public.s1_accounts, public.s1_sessions from anon, authenticated;

-- Create an account and log it in.
create or replace function public.s1_signup(p_username text, p_password text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_name  text := btrim(coalesce(p_username, ''));
  v_id    uuid;
  v_token text;
begin
  if char_length(v_name) < 3 or char_length(v_name) > 20 or v_name ~ '\s' then
    return json_build_object('ok', false, 'error', 'BAD_USERNAME');
  end if;
  if char_length(coalesce(p_password, '')) < 6 or octet_length(p_password) > 72 then
    return json_build_object('ok', false, 'error', 'BAD_PASSWORD');
  end if;
  begin
    insert into s1_accounts (username, username_key, pass_hash)
    values (v_name, lower(v_name), crypt(p_password, gen_salt('bf', 10)))
    returning id into v_id;
  exception when unique_violation then
    return json_build_object('ok', false, 'error', 'USERNAME_TAKEN');
  end;
  v_token := encode(gen_random_bytes(32), 'hex');
  insert into s1_sessions (token_hash, account_id)
  values (encode(digest(v_token, 'sha256'), 'hex'), v_id);
  return json_build_object('ok', true, 'token', v_token, 'username', v_name, 'state', null);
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
  insert into s1_sessions (token_hash, account_id)
  values (encode(digest(v_token, 'sha256'), 'hex'), a.id);
  return json_build_object('ok', true, 'token', v_token, 'username', a.username, 'state', a.state);
end $$;

-- Coming back to the game: check the saved login token and load the booklet.
create or replace function public.s1_session(p_token text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  a s1_accounts%rowtype;
begin
  select acc.* into a from s1_sessions s join s1_accounts acc on acc.id = s.account_id
  where s.token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex') and s.expires_at > now();
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  return json_build_object('ok', true, 'username', a.username, 'state', a.state);
end $$;

-- Save the booklet of the logged-in account.
create or replace function public.s1_save(p_token text, p_state jsonb)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id uuid;
begin
  if p_state is null or jsonb_typeof(p_state) <> 'object' or length(p_state::text) > 20000 then
    return json_build_object('ok', false, 'error', 'BAD_STATE');
  end if;
  select account_id into v_id from s1_sessions
  where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex') and expires_at > now();
  if not found then
    return json_build_object('ok', false, 'error', 'NO_SESSION');
  end if;
  update s1_accounts set state = p_state, updated_at = now() where id = v_id;
  return json_build_object('ok', true);
end $$;

-- Log out: the token stops working.
create or replace function public.s1_logout(p_token text)
returns json language plpgsql security definer set search_path = public, extensions as $$
begin
  delete from s1_sessions where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
  return json_build_object('ok', true);
end $$;

revoke execute on function
  public.s1_signup(text, text), public.s1_login(text, text), public.s1_session(text),
  public.s1_save(text, jsonb), public.s1_logout(text)
from public;
grant execute on function
  public.s1_signup(text, text), public.s1_login(text, text), public.s1_session(text),
  public.s1_save(text, jsonb), public.s1_logout(text)
to anon, authenticated;

-- Make the API notice the new functions straight away.
notify pgrst, 'reload schema';
