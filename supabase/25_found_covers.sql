-- 25: Geteilte Ausgaben-Cover dürfen auch offizielle Cover aus Open Library / Google Books sein
-- Ändert nur die erlaubten Bild-Adressen. Löscht und verändert keine Daten.
alter table public.edition_covers drop constraint if exists edition_covers_cover_url_check;
alter table public.edition_covers add constraint edition_covers_cover_url_check check (
  cover_url ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/covers/[0-9a-f-]+/[A-Za-z0-9._-]+\.jpg$'
  or cover_url ~ '^https://covers\.openlibrary\.org/b/id/[0-9]+-[SML]\.jpg$'
  or cover_url ~ '^https://books\.google\.com/books/content\?id=[A-Za-z0-9_-]+&printsec=frontcover&img=1&zoom=[0-9]$'
);

create or replace function public.set_edition_cover(p_isbn text, p_url text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'Nicht angemeldet'; end if;
  if public.is_banned() then raise exception 'Konto gesperrt'; end if;
  if p_isbn is null or p_isbn !~ '^(97[89][0-9]{10}|[0-9]{9}[0-9X])$' then raise exception 'Ungültige ISBN'; end if;
  if p_url is null or not (
       p_url ~ ('^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/covers/' || uid::text || '/[A-Za-z0-9._-]+\.jpg$')
    or p_url ~ '^https://covers\.openlibrary\.org/b/id/[0-9]+-[SML]\.jpg$'
    or p_url ~ '^https://books\.google\.com/books/content\?id=[A-Za-z0-9_-]+&printsec=frontcover&img=1&zoom=[0-9]$'
  ) then raise exception 'Ungültiges Bild'; end if;
  if not exists (select 1 from public.entries where user_id = uid and edition->>'i' = p_isbn) then raise exception 'Ausgabe nicht in deiner Bibliothek'; end if;
  insert into public.edition_covers (isbn, cover_url, user_id) values (p_isbn, p_url, uid)
  on conflict (isbn) do update set cover_url = excluded.cover_url, created_at = now()
    where public.edition_covers.user_id = uid;
  return found;
end $$;
revoke all on function public.set_edition_cover(text, text) from public, anon;
grant execute on function public.set_edition_cover(text, text) to authenticated;
notify pgrst, 'reload schema';
