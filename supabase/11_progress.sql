alter table public.entries add column if not exists progress_page int check (progress_page between 0 and 20000);
grant insert (progress_page), update (progress_page) on public.entries to authenticated;
