-- 28: Sicherheits-Härtung 2 (Prüfung vom 30.12.2026)
-- Wiederholt ausführbar. Löscht und verändert keine Einträge, Reviews, Listen oder Konten.

-- 1) Rechte für die App komplett neu setzen: zuerst alles entziehen, dann nur das Nötige erlauben.
--    Wichtig, falls das Supabase-Projekt noch die alten, zu weiten Standardrechte hat.
revoke all on all tables    in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
grant select on public.admin_log to authenticated;
grant delete, select on public.blocks to authenticated;
grant delete, select on public.comments to authenticated;
grant delete, select on public.entries to authenticated;
grant delete, insert, select, update on public.episode_ratings to authenticated;
grant delete, select on public.friendships to authenticated;
grant delete, select on public.likes to authenticated;
grant delete, select on public.list_items to authenticated;
grant delete, select on public.lists to authenticated;
grant delete, insert, select, update on public.notices to authenticated;
grant delete, insert, select, update on public.quotes to authenticated;
grant delete, select on public.recommendations to authenticated;
grant select on public.reports to authenticated;
grant delete, insert, select, update on public.season_ratings to authenticated;
grant delete, select on public.work_fixes to authenticated;
grant delete, select on public.works to authenticated;
grant select (active, body, id, source) on public.quotes to anon;
grant insert (blocked) on public.blocks to authenticated;
grant insert (body, entry_id, parent_id) on public.comments to authenticated;
grant select (cover_url, created_at, isbn) on public.edition_covers to authenticated;
grant insert (edition, feed_hidden, finished_on, imported, is_public, playtime_min, progress_page, rating, review, rewatches, spoiler, status, work_id, year_carry) on public.entries to authenticated;
grant update (edition, feed_hidden, finished_on, imported, is_public, playtime_min, progress_page, rating, review, rewatches, spoiler, status, year_carry) on public.entries to authenticated;
grant insert (addressee) on public.friendships to authenticated;
grant update (status) on public.friendships to authenticated;
grant insert (emoji, entry_id) on public.likes to authenticated;
grant insert (list_id, note, position, work_id) on public.list_items to authenticated;
grant update (note, position) on public.list_items to authenticated;
grant insert (description, is_public, ranked, title) on public.lists to authenticated;
grant update (description, is_public, ranked, title, updated_at) on public.lists to authenticated;
grant select (avatar_url, bio, created_at, display_name, id, is_private, share_watchlist, username) on public.profiles to authenticated;
grant update (avatar_url, bio, display_name, goals, is_private, media, notif_seen_at, share_watchlist, username) on public.profiles to authenticated;
grant insert (note, to_user, work_id) on public.recommendations to authenticated;
grant update (dismissed) on public.recommendations to authenticated;
grant insert (comment_id, entry_id, note, profile_id, reason) on public.reports to authenticated;
grant insert (from_work, to_work) on public.work_fixes to authenticated;
grant insert (cover_url, creator, seasons, source, source_id, title, type, year) on public.works to authenticated;
grant update (cover_url, creator, seasons, title, year) on public.works to authenticated;
-- Neue Tabellen und Funktionen sind künftig erst einmal zu
alter default privileges in schema public revoke all on tables    from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke all on functions from anon;

-- 2) Wer mit wem befreundet ist und wer wen blockiert, erfahren nur noch die Beteiligten
create or replace function public.are_friends(a uuid, b uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (select auth.uid()) in (a, b) and exists (
    select 1 from public.friendships f
    where f.status = 'accepted'
      and ((f.requester = a and f.addressee = b) or (f.requester = b and f.addressee = a)));
$$;
create or replace function public.blocked_pair(a uuid, b uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select a is not null and b is not null and a <> b and (select auth.uid()) in (a, b) and exists (
    select 1 from public.blocks k where (k.blocker = a and k.blocked = b) or (k.blocker = b and k.blocked = a));
$$;

-- 3) Auch Admins sehen private Einträge, private Notizen und Watchlists anderer nicht mehr.
--    Gemeldete Inhalte sieht der Admin weiterhin im Admin-Bereich.
drop policy if exists "Admin sieht Einträge"   on public.entries;
drop policy if exists "Admin sieht Kommentare" on public.comments;

-- 4) Neuigkeiten: Kommentare unter Beiträgen, die ich nicht mehr sehen darf, werden nicht mehr geliefert
create or replace function public.my_activity(p_limit int default 40)
returns table (kind text, actor uuid, entry_id uuid, work_id bigint, body text, emoji text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select * from (
    select 'like'::text, l.user_id, l.entry_id, e.work_id, null::text, l.emoji, l.created_at
      from public.likes l join public.entries e on e.id = l.entry_id
      where e.user_id = (select auth.uid()) and l.user_id <> (select auth.uid())
        and not public.blocked_pair((select auth.uid()), l.user_id)
    union all
    select k.kind, k.user_id, k.entry_id, k.work_id, left(k.body, 200), null::text, k.created_at from (
      select c.user_id, c.entry_id, e.work_id, c.body, c.created_at, e.user_id as owner,
        case
          when pc.user_id = (select auth.uid()) then 'answer'
          when public.mentions_me(c.body) then 'mention'
          when e.user_id = (select auth.uid()) then 'comment'
          when exists (select 1 from public.comments m where m.entry_id = c.entry_id and m.user_id = (select auth.uid()) and m.created_at < c.created_at) then 'reply'
        end as kind
      from public.comments c
      join public.entries e on e.id = c.entry_id
      left join public.comments pc on pc.id = c.parent_id
      where c.user_id <> (select auth.uid())
        and not public.blocked_pair((select auth.uid()), c.user_id)
    ) k where k.kind is not null and (k.owner = (select auth.uid()) or public.can_see_entry(k.entry_id))
  ) a
  order by 7 desc
  limit least(greatest(p_limit, 1), 100);
$$;

-- 5) Neues Konto ohne Namen: nicht mehr den Anfang der E-Mail-Adresse als sichtbaren Namen nehmen
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, left(coalesce(trim(new.raw_user_meta_data ->> 'display_name'), ''), 40));
  return new;
end $$;

-- 6) Katalog: nur Bilder von den bekannten Quellen, keine übergrossen Daten
create or replace function public.works_clean() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.cover_url is not null and new.cover_url !~ '^https://(image\.tmdb\.org|covers\.openlibrary\.org|books\.google\.com|books\.googleusercontent\.com|media\.rawg\.io)/' then new.cover_url := null; end if;
  if new.cover_url is not null and char_length(new.cover_url) > 500 then new.cover_url := null; end if;
  if cardinality(new.seasons) > 200 then new.seasons := null; end if;
  return new;
end $$;
revoke all on function public.works_clean() from public, anon, authenticated;
drop trigger if exists works_clean on public.works;
create trigger works_clean before insert on public.works for each row execute function public.works_clean();

-- 7) Selbst hochgeladene Bilder werden nur noch vom Admin für alle geteilt (offizielle Cover weiterhin von allen)
create or replace function public.set_work_cover(p_work bigint, p_url text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'Nicht angemeldet'; end if;
  if not public.is_admin() then raise exception 'Nur für Admins'; end if;
  if p_url is null or p_url !~ ('^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/covers/' || uid::text || '/[A-Za-z0-9._-]+\.jpg$') then raise exception 'Ungültiges Bild'; end if;
  if not exists (select 1 from public.entries where work_id = p_work and user_id = uid) then raise exception 'Titel nicht in deiner Bibliothek'; end if;
  update public.works set cover_url = p_url, cover_by = uid
   where id = p_work and (cover_url is null or cover_url = '' or cover_url like 'https://covers.openlibrary.org/b/isbn/%' or cover_by = uid);
  return found;
end $$;
create or replace function public.set_edition_cover(p_isbn text, p_url text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'Nicht angemeldet'; end if;
  if public.is_banned() then raise exception 'Konto gesperrt'; end if;
  if p_isbn is null or p_isbn !~ '^(97[89][0-9]{10}|[0-9]{9}[0-9X])$' then raise exception 'Ungültige ISBN'; end if;
  if p_url is null or not (
       (public.is_admin() and p_url ~ ('^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/covers/' || uid::text || '/[A-Za-z0-9._-]+\.jpg$'))
    or p_url ~ '^https://covers\.openlibrary\.org/b/id/[0-9]+-[SML]\.jpg$'
    or p_url ~ '^https://books\.google\.com/books/content\?id=[A-Za-z0-9_-]+&printsec=frontcover&img=1&zoom=[0-9]$'
  ) then raise exception 'Ungültiges Bild'; end if;
  if not exists (select 1 from public.entries where user_id = uid and edition->>'i' = p_isbn) then raise exception 'Ausgabe nicht in deiner Bibliothek'; end if;
  insert into public.edition_covers (isbn, cover_url, user_id) values (p_isbn, p_url, uid)
  on conflict (isbn) do update set cover_url = excluded.cover_url, created_at = now()
    where public.edition_covers.user_id = uid;
  return found;
end $$;
create or replace function public.set_work_stats(p_work bigint, p_runtime int, p_pages int)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  if public.is_banned() or not exists (select 1 from public.entries where work_id = p_work and user_id = auth.uid()) then return; end if;
  update public.works
     set runtime = coalesce(runtime, case when p_runtime between 1 and 6000 then p_runtime end),
         pages   = coalesce(pages,   case when p_pages between 1 and 20000 then p_pages end)
   where id = p_work;
end $$;

-- 8) Bilder hochladen: nicht für Gesperrte, höchstens 200 Dateien pro Person
create or replace function public.can_upload() returns boolean
language sql stable security definer set search_path = '' as $$
  select (select auth.uid()) is not null and not public.is_banned() and (public.is_admin() or
    (select count(*) from storage.objects o where o.bucket_id = 'covers' and o.name like (select auth.uid())::text || '/%') < 200);
$$;
revoke all on function public.can_upload() from public, anon;
grant execute on function public.can_upload() to authenticated;
drop policy if exists "covers_insert_own" on storage.objects;
create policy "covers_insert_own" on storage.objects for insert to authenticated
  with check (bucket_id = 'covers' and (storage.foldername(name))[1] = (select auth.uid())::text and public.can_upload());

-- 9) Obergrenzen gegen Missbrauch (weit über normaler Nutzung, auch bei grossen Importen)
create index if not exists works_created_by_idx on public.works (created_by, created_at);
create or replace function public.total_limit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare uid uuid := (select auth.uid()); n int;
begin
  if uid is null or public.is_admin() then return null; end if;
  if TG_TABLE_NAME = 'entries' then select count(*) into n from public.entries where user_id = uid;
  elsif TG_TABLE_NAME = 'works' then select count(*) into n from public.works where created_by = uid and created_at > now() - interval '1 day';
  elsif TG_TABLE_NAME = 'lists' then select count(*) into n from public.lists where user_id = uid;
  elsif TG_TABLE_NAME = 'list_items' then select count(*) into n from public.list_items i join public.lists l on l.id = i.list_id where l.user_id = uid;
  end if;
  if n > TG_ARGV[0]::int then raise exception 'Obergrenze erreicht. Bitte melde dich beim Betreiber.' using errcode = 'P0001'; end if;
  return null;
end $$;
revoke all on function public.total_limit() from public, anon, authenticated;
drop trigger if exists tl_entries on public.entries;
create trigger tl_entries after insert on public.entries for each statement execute function public.total_limit('50000');
drop trigger if exists tl_works on public.works;
create trigger tl_works after insert on public.works for each statement execute function public.total_limit('10000');
drop trigger if exists tl_lists on public.lists;
create trigger tl_lists after insert on public.lists for each statement execute function public.total_limit('500');
drop trigger if exists tl_list_items on public.list_items;
create trigger tl_list_items after insert on public.list_items for each statement execute function public.total_limit('50000');
drop trigger if exists rl_likes on public.likes;
create trigger rl_likes before insert on public.likes for each row execute function public.rate_limit('user_id', '300', '1 hour');
drop trigger if exists rl_blocks on public.blocks;
create trigger rl_blocks before insert on public.blocks for each row execute function public.rate_limit('blocker', '200', '1 day');
drop trigger if exists rl_work_fixes on public.work_fixes;
create trigger rl_work_fixes before insert on public.work_fixes for each row execute function public.rate_limit('user_id', '300', '1 day');

-- 10) Live-Kanal: die App benutzt ihn nicht, also wird darüber auch nichts gesendet
do $$ declare t record; begin
  for t in select tablename from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' loop
    execute format('alter publication supabase_realtime drop table public.%I', t.tablename);
  end loop;
end $$;

-- 11) Ausgabe-Angaben eines Buchs: nur die erwarteten Felder und Arten speichern
create or replace function public.entries_clean() returns trigger
language plpgsql set search_path = '' as $$
declare k text; v jsonb; r jsonb := '{}'::jsonb;
begin
  if new.edition is null then return new; end if;
  if jsonb_typeof(new.edition) <> 'object' then new.edition := null; return new; end if;
  for k, v in select * from jsonb_each(new.edition) loop
    if k in ('n', 'y') then
      if (v #>> '{}') ~ '^[0-9]{1,5}$' then r := r || jsonb_build_object(k, (v #>> '{}')::int); end if;
    elsif k = 'c' then
      if jsonb_typeof(v) = 'string' and (v #>> '{}') ~ '^https://([a-z0-9]+\.supabase\.co/storage/v1/object/public/covers|image\.tmdb\.org|covers\.openlibrary\.org|books\.google\.com|books\.googleusercontent\.com|media\.rawg\.io)/' then r := r || jsonb_build_object(k, v); end if;
    elsif jsonb_typeof(v) in ('string', 'number', 'boolean') and char_length(k) <= 10 and char_length(v #>> '{}') <= 300 then r := r || jsonb_build_object(k, v);
    end if;
  end loop;
  new.edition := nullif(r, '{}'::jsonb);
  return new;
end $$;
revoke all on function public.entries_clean() from public, anon, authenticated;
drop trigger if exists entries_clean on public.entries;
create trigger entries_clean before insert or update of edition on public.entries for each row execute function public.entries_clean();

notify pgrst, 'reload schema';
