-- PlotPals 15: Staffel-Bewertungen
-- Kann gefahrlos mehrmals ausgeführt werden.
create table if not exists public.season_ratings (
  entry_id  uuid not null references public.entries(id) on delete cascade,
  season    smallint not null check (season between 1 and 99),
  rating    numeric(2,1) not null check (rating between 0.5 and 5 and rating * 2 = floor(rating * 2)),
  primary key (entry_id, season)
);
alter table public.season_ratings enable row level security;
drop policy if exists "Staffeln sehen" on public.season_ratings;
drop policy if exists "Staffeln schreiben" on public.season_ratings;
create policy "Staffeln sehen" on public.season_ratings for select to authenticated
  using (public.can_see_entry(entry_id));
create policy "Staffeln schreiben" on public.season_ratings for all to authenticated
  using (exists (select 1 from public.entries e where e.id = entry_id and e.user_id = (select auth.uid())))
  with check (exists (select 1 from public.entries e where e.id = entry_id and e.user_id = (select auth.uid())));
grant select, insert, update, delete on public.season_ratings to authenticated;
