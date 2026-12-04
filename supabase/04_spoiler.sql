-- PlotPals: Spoiler-Markierung für Reviews
alter table public.entries add column if not exists spoiler boolean not null default false;
grant insert (spoiler), update (spoiler) on public.entries to authenticated;
