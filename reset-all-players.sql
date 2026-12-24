-- Ace of Leaders: start everyone again from zero.
--
-- THIS CANNOT BE UNDONE. Run it in the Supabase SQL Editor only when you really want a fresh start.
-- Run supabase-setup.sql first, so that everyone's starting packs are 100.
--
-- What it does:
--   * empties every player's booklet (all collected cards) and sets "packs opened" back to 0,
--     so every score on the leaderboard becomes 0
--   * removes all extra packs given by codes or by the admin, so everyone has exactly 100 packs
--   * clears all requests for more packs
--   * clears all trade offers between players
--   * clears every Guess the Leader game, and everyone's wins and losses in it
-- What it keeps:
--   * the accounts themselves: usernames and passwords still work, nobody has to sign up again
--   * the admin password
--   * the codes list (used codes stay used, unused codes still work)

begin;

update public.s1_accounts
   set state = '{}'::jsonb,
       bonus = 0,
       updated_at = now()
 where true;

delete from public.s1_requests where true;
delete from public.s1_trades where true;
delete from public.s1_gl_rooms where true;
delete from public.s1_gl_stats where true;

-- Optional: also throw away every code, used or not. Remove the two dashes to switch it on.
-- delete from public.s1_codes where true;

commit;

-- Check: every row should show 0 packs opened and a limit of 100.
select username,
       public.s1_int(state -> 'total') as packs_opened,
       100 + bonus as pack_limit
  from public.s1_accounts
 order by username;
