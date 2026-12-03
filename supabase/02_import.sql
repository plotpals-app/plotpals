-- PlotPals: Erweiterung für den Import (Letterboxd, Goodreads)
-- Importierte Einträge werden markiert, damit sie den Feed nicht überfluten.
alter table public.entries add column if not exists imported boolean not null default false;
grant insert (imported) on public.entries to authenticated;
