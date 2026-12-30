-- 27: Titel und Seitenzahl pro Ausgabe (ISBN) mit allen teilen
-- Neue Tabelle, verändert und löscht keine bestehenden Daten.
-- Jede Person hat pro ISBN eine Stimme. Angezeigt wird, was die meisten sagen, bei Gleichstand das Neueste.
create table if not exists public.edition_facts (
  isbn       text not null check (isbn ~ '^97[89][0-9]{10}$'),
  user_id    uuid not null references auth.users(id) on delete cascade,
  pages      int  check (pages between 1 and 20000),
  title      text check (char_length(title) between 1 and 200),
  updated_at timestamptz not null default now(),
  primary key (isbn, user_id)
);
create index if not exists edition_facts_user on public.edition_facts (user_id, updated_at);
alter table public.edition_facts enable row level security;
-- Kein direkter Zugriff: gelesen und geschrieben wird nur über die Funktionen unten
revoke all on public.edition_facts from public, anon, authenticated;

-- ISBN-10 und ISBN-13 desselben Buchs zusammenführen
create or replace function public.isbn13(p text)
returns text language plpgsql immutable set search_path = '' as $$
declare c text := upper(regexp_replace(coalesce(p, ''), '[^0-9Xx]', '', 'g')); b text; s int := 0; i int;
begin
  if c ~ '^97[89][0-9]{10}$' then return c; end if;
  if c !~ '^[0-9]{9}[0-9X]$' then return null; end if;
  b := '978' || left(c, 9);
  for i in 1..12 loop s := s + substr(b, i, 1)::int * (case when i % 2 = 0 then 3 else 1 end); end loop;
  return b || ((10 - s % 10) % 10)::text;
end $$;
revoke all on function public.isbn13(text) from public, anon, authenticated;

create or replace function public.set_edition_facts(p_isbn text, p_pages int, p_title text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); k text := public.isbn13(p_isbn); t text := nullif(btrim(regexp_replace(coalesce(p_title, ''), '[[:cntrl:][:space:]]+', ' ', 'g')), '');
begin
  if uid is null then raise exception 'Nicht angemeldet'; end if;
  if public.is_banned() then raise exception 'Konto gesperrt'; end if;
  if k is null then raise exception 'Ungültige ISBN'; end if;
  if p_pages is null and t is null then
    delete from public.edition_facts where isbn = k and user_id = uid; return true;
  end if;
  if p_pages is not null and p_pages not between 1 and 20000 then raise exception 'Ungültige Seitenzahl'; end if;
  if char_length(t) > 200 or t ~* '(://|www\.|<|>)' then raise exception 'Ungültiger Titel'; end if;
  if not exists (select 1 from public.entries where user_id = uid and public.isbn13(edition->>'i') = k) then raise exception 'Ausgabe nicht in deiner Bibliothek'; end if;
  if not public.is_admin() and (select count(*) from public.edition_facts where user_id = uid and updated_at > now() - interval '1 day') >= 300 then
    raise exception 'Zu viele Aktionen in kurzer Zeit. Bitte warte einen Moment.'; end if;
  insert into public.edition_facts (isbn, user_id, pages, title) values (k, uid, p_pages, t)
  on conflict (isbn, user_id) do update set pages = excluded.pages, title = excluded.title, updated_at = now();
  return true;
end $$;

create or replace function public.get_edition_facts(p_isbns text[])
returns table (isbn text, pages int, title text) language sql stable security definer set search_path = '' as $$
  with f as (
    select e.isbn, e.pages, e.title, e.updated_at from public.edition_facts e
    join public.profiles p on p.id = e.user_id
    where auth.uid() is not null and (p.banned_until is null or p.banned_until <= now())
      and e.isbn in (select public.isbn13(x) from unnest(p_isbns[1:200]) x)),
  pg as (select distinct on (f.isbn) f.isbn, f.pages from f where f.pages is not null group by f.isbn, f.pages order by f.isbn, count(*) desc, max(f.updated_at) desc),
  ti as (select distinct on (f.isbn) f.isbn, f.title from f where f.title is not null group by f.isbn, f.title order by f.isbn, count(*) desc, max(f.updated_at) desc)
  select k.isbn, pg.pages, ti.title from (select distinct f.isbn from f) k left join pg on pg.isbn = k.isbn left join ti on ti.isbn = k.isbn;
$$;

create or replace function public.admin_clear_edition_facts(p_isbn text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Nur für Admins'; end if;
  delete from public.edition_facts where isbn = public.isbn13(p_isbn);
  insert into public.admin_log (admin_id, action, target, detail) values (auth.uid(), 'Ausgaben-Angaben entfernt', p_isbn, '');
end $$;

revoke all on function public.set_edition_facts(text, int, text), public.get_edition_facts(text[]), public.admin_clear_edition_facts(text) from public, anon;
grant execute on function public.set_edition_facts(text, int, text), public.get_edition_facts(text[]), public.admin_clear_edition_facts(text) to authenticated;
notify pgrst, 'reload schema';
