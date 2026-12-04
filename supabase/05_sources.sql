alter table public.works drop constraint if exists works_source_check;
alter table public.works add constraint works_source_check check (source in ('tmdb','igdb','openlibrary','googlebooks','rawg','manual'));
