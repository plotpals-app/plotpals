alter table public.entries add column if not exists playtime_min int check (playtime_min between 1 and 600000);
grant insert (playtime_min), update (playtime_min) on public.entries to authenticated;
