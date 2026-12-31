-- 29: Angaben des Admins zu einer Ausgabe (Titel, Seitenzahl) gelten immer.
-- Sonst entscheidet wie bisher die Mehrheit, bei Gleichstand das Neueste.
-- Ändert nur die Abfrage, löscht und verändert keine Daten.
create or replace function public.get_edition_facts(p_isbns text[])
returns table (isbn text, pages int, title text) language sql stable security definer set search_path = '' as $$
  with f as (
    select e.isbn, e.pages, e.title, e.updated_at, (p.role = 'admin') as adm from public.edition_facts e
    join public.profiles p on p.id = e.user_id
    where auth.uid() is not null and (p.banned_until is null or p.banned_until <= now())
      and e.isbn in (select public.isbn13(x) from unnest(p_isbns[1:200]) x)),
  pg as (select distinct on (f.isbn) f.isbn, f.pages from f where f.pages is not null group by f.isbn, f.pages order by f.isbn, bool_or(f.adm) desc, count(*) desc, max(f.updated_at) desc),
  ti as (select distinct on (f.isbn) f.isbn, f.title from f where f.title is not null group by f.isbn, f.title order by f.isbn, bool_or(f.adm) desc, count(*) desc, max(f.updated_at) desc)
  select k.isbn, pg.pages, ti.title from (select distinct f.isbn from f) k left join pg on pg.isbn = k.isbn left join ti on ti.isbn = k.isbn;
$$;
revoke all on function public.get_edition_facts(text[]) from public, anon;
grant execute on function public.get_edition_facts(text[]) to authenticated;
