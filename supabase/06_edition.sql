alter table public.entries add column if not exists edition jsonb check (edition is null or pg_column_size(edition) <= 2000);
grant insert (edition), update (edition) on public.entries to authenticated;
