-- 17: Nochmal gesehen / gelesen / gespielt
-- Weitere Daten, an denen ein Titel erneut beendet wurde (das erste Datum bleibt in finished_on).
alter table public.entries add column if not exists rewatches date[] not null default '{}';
alter table public.entries drop constraint if exists entries_rewatches_max;
alter table public.entries add constraint entries_rewatches_max check (cardinality(rewatches) <= 200);
grant insert (rewatches), update (rewatches) on public.entries to authenticated;

-- Supabase soll die neue Spalte sofort kennen
notify pgrst, 'reload schema';
