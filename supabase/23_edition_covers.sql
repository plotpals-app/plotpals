-- 23: Eigene Cover pro Ausgabe (ISBN) mit allen teilen
-- Neue Tabelle, verändert und löscht keine bestehenden Daten.

create table if not exists public.edition_covers (
  isbn text primary key check (isbn ~ '^(97[89][0-9]{10}|[0-9]{9}[0-9X])$'),
  cover_url text not null check (cover_url ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/covers/[0-9a-f-]+/[A-Za-z0-9._-]+\.jpg$'),
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.edition_covers enable row level security;

-- Lesen: alle Angemeldeten, aber ohne zu verraten, wer es hochgeladen hat
drop policy if exists edition_covers_read on public.edition_covers;
create policy edition_covers_read on public.edition_covers for select to authenticated using (true);
revoke all on public.edition_covers from public, anon, authenticated;
grant select (isbn, cover_url, created_at) on public.edition_covers to authenticated;

-- Schreiben nur über diese Funktion: eigenes Bild, Buch mit dieser ISBN in der eigenen Bibliothek,
-- und ein vorhandenes Cover einer anderen Person wird nicht überschrieben.
create or replace function public.set_edition_cover(p_isbn text, p_url text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'Nicht angemeldet'; end if;
  if public.is_banned() then raise exception 'Konto gesperrt'; end if;
  if p_isbn is null or p_isbn !~ '^(97[89][0-9]{10}|[0-9]{9}[0-9X])$' then raise exception 'Ungültige ISBN'; end if;
  if p_url is null or p_url !~ ('^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/covers/' || uid::text || '/[A-Za-z0-9._-]+\.jpg$') then raise exception 'Ungültiges Bild'; end if;
  if not exists (select 1 from public.entries where user_id = uid and edition->>'i' = p_isbn) then raise exception 'Ausgabe nicht in deiner Bibliothek'; end if;
  insert into public.edition_covers (isbn, cover_url, user_id) values (p_isbn, p_url, uid)
  on conflict (isbn) do update set cover_url = excluded.cover_url, created_at = now()
    where public.edition_covers.user_id = uid;
  return found;
end $$;
revoke all on function public.set_edition_cover(text, text) from public, anon;
grant execute on function public.set_edition_cover(text, text) to authenticated;

create or replace function public.admin_clear_edition_cover(p_isbn text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Nur für Admins'; end if;
  delete from public.edition_covers where isbn = p_isbn;
  insert into public.admin_log (admin_id, action, target, detail) values (auth.uid(), 'Ausgaben-Cover entfernt', p_isbn, '');
end $$;
revoke all on function public.admin_clear_edition_cover(text) from public, anon;
grant execute on function public.admin_clear_edition_cover(text) to authenticated;

notify pgrst, 'reload schema';
