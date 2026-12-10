-- 18: Welche Medien jemand festhält (Film, Serie, Buch, Game). Leer = alle.
alter table public.profiles add column if not exists media text[];
alter table public.profiles drop constraint if exists profiles_media_ok;
alter table public.profiles add constraint profiles_media_ok check (media is null or (cardinality(media) between 1 and 4 and media <@ array['film','serie','buch','game']::text[]));
grant update (media) on public.profiles to authenticated;
notify pgrst, 'reload schema';
