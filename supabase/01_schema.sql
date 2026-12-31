-- =====================================================================
-- PlotPals – Datenbank, Version 1
-- Einmal komplett im Supabase SQL Editor ausführen (alles markieren → Run).
--
-- Enthält: Tabellen, Sicherheitsregeln (Row Level Security),
-- ausdrückliche Freigaben für die App (nötig seit Mai 2026),
-- automatische Profile bei Registrierung, Admin-Bereich und Live-Updates.
-- =====================================================================

-- ---------- Grundtypen ----------
create type public.media_type   as enum ('film', 'serie', 'buch', 'game');
create type public.entry_status as enum ('watchlist', 'doing', 'done');

-- ---------- Profile (eins pro Konto) ----------
create table public.profiles (
  id              uuid primary key references auth.users(id) on delete cascade,
  username        text unique check (username ~ '^[a-z0-9_.]{3,20}$'),
  display_name    text not null default '' check (char_length(display_name) <= 40),
  bio             text not null default '' check (char_length(bio) <= 300),
  share_watchlist boolean not null default false,   -- Watchlist für Freunde sichtbar?
  role            text not null default 'user' check (role in ('user', 'admin')),  -- nur per SQL änderbar
  banned_until    timestamptz,                       -- gesperrt bis (infinity = für immer)
  last_seen_at    timestamptz not null default now(),-- zuletzt in der App (für die Zahlen)
  created_at      timestamptz not null default now()
);

-- ---------- Werke: gemeinsamer Katalog (TMDB, IGDB, Open Library oder von Hand) ----------
create table public.works (
  id          bigint generated always as identity primary key,
  type        public.media_type not null,
  source      text not null check (source in ('tmdb', 'igdb', 'openlibrary', 'googlebooks', 'rawg', 'manual')),
  source_id   text not null check (char_length(source_id) between 1 and 100),
  title       text not null check (char_length(title) between 1 and 300),
  year        int  check (year between 1000 and 2100),
  creator     text check (char_length(creator) <= 200),            -- Regie, Autor:in, Studio
  cover_url   text check (cover_url is null or cover_url ~ '^https://'),
  seasons     int[],                                               -- Folgen pro Staffel (nur Serien)
  created_by  uuid default auth.uid() references auth.users(id) on delete set null,
  cover_by    uuid,                                                -- wer ein eigenes Cover geteilt hat
  created_at  timestamptz not null default now(),
  unique (type, source, source_id)
);
create index works_title_idx on public.works (lower(title));

-- ---------- Einträge im Logbuch ----------
create table public.entries (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  work_id      bigint not null references public.works(id) on delete cascade,
  status       public.entry_status not null default 'watchlist',
  rating       numeric(2,1) check (rating is null or (rating between 0.5 and 5 and rating * 2 = floor(rating * 2))),
  review       text check (char_length(review) <= 6000),
  finished_on  date,
  is_public    boolean not null default true,   -- für Freunde/Community sichtbar (außer Watchlist)
  imported     boolean not null default false,  -- aus Letterboxd/Goodreads übernommen (nicht im Feed)
  spoiler      boolean not null default false,  -- Review enthält Spoiler (wird verdeckt)
  edition      jsonb check (edition is null or pg_column_size(edition) <= 2000),  -- gewählte Buchausgabe
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (user_id, work_id)
);
create index entries_user_idx    on public.entries (user_id, updated_at desc);
create index entries_work_idx    on public.entries (work_id);
create index entries_updated_idx on public.entries (updated_at desc);

-- ---------- Bewertung einzelner Folgen ----------
create table public.episode_ratings (
  entry_id  uuid not null references public.entries(id) on delete cascade,
  season    smallint not null check (season between 1 and 99),
  episode   smallint not null check (episode between 1 and 999),
  rating    numeric(2,1) check (rating is null or (rating between 0.5 and 5 and rating * 2 = floor(rating * 2))),
  note      text check (char_length(note) <= 500),
  primary key (entry_id, season, episode)
);

-- ---------- Freundschaften ----------
create table public.friendships (
  requester   uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  addressee   uuid not null references public.profiles(id) on delete cascade,
  status      text not null default 'pending' check (status in ('pending', 'accepted')),
  created_at  timestamptz not null default now(),
  primary key (requester, addressee),
  check (requester <> addressee)
);
-- pro Paar nur eine Freundschaft, egal wer angefragt hat
create unique index friendships_pair_idx
  on public.friendships (least(requester, addressee), greatest(requester, addressee));
create index friendships_addressee_idx on public.friendships (addressee);

-- ---------- Daumen hoch ----------
create table public.likes (
  user_id     uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  entry_id    uuid not null references public.entries(id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (user_id, entry_id)
);
create index likes_entry_idx on public.likes (entry_id);

-- ---------- Kommentare ----------
create table public.comments (
  id          uuid primary key default gen_random_uuid(),
  entry_id    uuid not null references public.entries(id) on delete cascade,
  user_id     uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  body        text not null check (char_length(trim(body)) between 1 and 2000),
  created_at  timestamptz not null default now()
);
create index comments_entry_idx on public.comments (entry_id, created_at);

-- ---------- Empfehlungen an Freunde ----------
create table public.recommendations (
  id          uuid primary key default gen_random_uuid(),
  from_user   uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  to_user     uuid not null references public.profiles(id) on delete cascade,
  work_id     bigint not null references public.works(id) on delete cascade,
  note        text check (char_length(note) <= 1000),
  dismissed   boolean not null default false,
  created_at  timestamptz not null default now(),
  check (from_user <> to_user)
);
create index recommendations_to_idx on public.recommendations (to_user, created_at desc);

-- =====================================================================
-- Hilfsfunktionen für die Sicherheitsregeln
-- =====================================================================

-- Sind zwei Personen befreundet?
create or replace function public.are_friends(a uuid, b uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.friendships f
    where f.status = 'accepted'
      and ((f.requester = a and f.addressee = b) or (f.requester = b and f.addressee = a))
  );
$$;

-- Darf die angemeldete Person diesen Eintrag sehen?
--   eigene Einträge: immer
--   fremde Einträge: wenn öffentlich und nicht auf der Watchlist
--   fremde Watchlist: nur Freunde, und nur wenn geteilt
create or replace function public.can_see_entry(eid uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
    from public.entries e
    join public.profiles p on p.id = e.user_id
    where e.id = eid
      and (
        e.user_id = auth.uid()
        or (e.is_public and e.status <> 'watchlist')
        or (e.status = 'watchlist' and p.share_watchlist and public.are_friends(e.user_id, auth.uid()))
      )
  );
$$;

-- =====================================================================
-- Automatik
-- =====================================================================

-- Neues Konto → Profil anlegen (Name aus der Registrierung oder aus der E-Mail)
create or replace function public.handle_new_user()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    left(coalesce(nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''), split_part(new.email, '@', 1), ''), 40)
  );
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Änderungszeit automatisch setzen
create or replace function public.touch_updated_at()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

create trigger entries_touch
  before update on public.entries
  for each row execute function public.touch_updated_at();

-- =====================================================================
-- Sicherheitsregeln (Row Level Security): wer darf was
-- =====================================================================
alter table public.profiles        enable row level security;
alter table public.works           enable row level security;
alter table public.entries         enable row level security;
alter table public.episode_ratings enable row level security;
alter table public.friendships     enable row level security;
alter table public.likes           enable row level security;
alter table public.comments        enable row level security;
alter table public.recommendations enable row level security;

-- Profile: alle Angemeldeten sehen Profile, ändern nur das eigene
create policy "Profile sehen"    on public.profiles for select to authenticated using (true);
create policy "Profil bearbeiten" on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- Werke: alle Angemeldeten lesen den Katalog und dürfen neue Werke eintragen
create policy "Werke sehen"     on public.works for select to authenticated using (true);
create policy "Werk eintragen"  on public.works for insert to authenticated
  with check (created_by = (select auth.uid()));

-- Einträge
create policy "Einträge sehen" on public.entries for select to authenticated
  using (
    user_id = (select auth.uid())
    or (is_public and status <> 'watchlist')
    or (status = 'watchlist'
        and exists (select 1 from public.profiles p where p.id = entries.user_id and p.share_watchlist)
        and public.are_friends(user_id, (select auth.uid())))
  );
create policy "Eintrag anlegen"    on public.entries for insert to authenticated with check (user_id = (select auth.uid()));
create policy "Eintrag bearbeiten" on public.entries for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Eintrag löschen"    on public.entries for delete to authenticated using (user_id = (select auth.uid()));

-- Folgen-Bewertungen: sichtbar wie der Eintrag, schreiben nur der Besitzer
create policy "Folgen sehen" on public.episode_ratings for select to authenticated
  using (public.can_see_entry(entry_id));
create policy "Folgen schreiben" on public.episode_ratings for all to authenticated
  using (exists (select 1 from public.entries e where e.id = entry_id and e.user_id = (select auth.uid())))
  with check (exists (select 1 from public.entries e where e.id = entry_id and e.user_id = (select auth.uid())));

-- Freundschaften: nur die beiden Beteiligten sehen sie
create policy "Freundschaften sehen" on public.friendships for select to authenticated
  using ((select auth.uid()) in (requester, addressee));
create policy "Anfrage senden" on public.friendships for insert to authenticated
  with check (requester = (select auth.uid()) and status = 'pending');
create policy "Anfrage annehmen" on public.friendships for update to authenticated
  using (addressee = (select auth.uid())) with check (addressee = (select auth.uid()) and status = 'accepted');
create policy "Freundschaft beenden" on public.friendships for delete to authenticated
  using ((select auth.uid()) in (requester, addressee));

-- Daumen hoch: sichtbar wie der Eintrag, setzen/entfernen nur den eigenen
create policy "Likes sehen" on public.likes for select to authenticated using (public.can_see_entry(entry_id));
create policy "Liken"       on public.likes for insert to authenticated
  with check (user_id = (select auth.uid()) and public.can_see_entry(entry_id));
create policy "Like entfernen" on public.likes for delete to authenticated using (user_id = (select auth.uid()));

-- Kommentare: sichtbar wie der Eintrag; löschen darf Verfasser:in oder Besitzer:in des Eintrags
create policy "Kommentare sehen" on public.comments for select to authenticated using (public.can_see_entry(entry_id));
create policy "Kommentieren"     on public.comments for insert to authenticated
  with check (user_id = (select auth.uid()) and public.can_see_entry(entry_id));
create policy "Kommentar löschen" on public.comments for delete to authenticated
  using (user_id = (select auth.uid())
         or exists (select 1 from public.entries e where e.id = entry_id and e.user_id = (select auth.uid())));

-- Empfehlungen: nur an Freunde; sehen nur Absender und Empfänger
create policy "Empfehlungen sehen" on public.recommendations for select to authenticated
  using ((select auth.uid()) in (from_user, to_user));
create policy "Empfehlen" on public.recommendations for insert to authenticated
  with check (from_user = (select auth.uid()) and public.are_friends(from_user, to_user));
create policy "Empfehlung ausblenden" on public.recommendations for update to authenticated
  using (to_user = (select auth.uid())) with check (to_user = (select auth.uid()));
create policy "Empfehlung zurückziehen" on public.recommendations for delete to authenticated
  using (from_user = (select auth.uid()));

-- =====================================================================
-- Freigaben für die App (Data API). Seit Mai 2026 bei neuen Projekten Pflicht.
-- Nur angemeldete Nutzer bekommen Zugriff, anonyme Besucher gar keinen.
-- Spalten-genaue Freigaben verhindern, dass z. B. jemand fremde IDs umschreibt.
-- =====================================================================
grant usage on schema public to authenticated;

grant select on public.profiles to authenticated;
grant update (username, display_name, bio, share_watchlist) on public.profiles to authenticated;

grant select on public.works to authenticated;
grant insert (type, source, source_id, title, year, creator, cover_url, seasons) on public.works to authenticated;
grant usage, select on all sequences in schema public to authenticated;

grant select, delete on public.entries to authenticated;
grant insert (work_id, status, rating, review, finished_on, is_public, imported, spoiler, edition) on public.entries to authenticated;
grant update (status, rating, review, finished_on, is_public, spoiler, edition) on public.entries to authenticated;

grant select, insert, update, delete on public.episode_ratings to authenticated;

grant select, delete on public.friendships to authenticated;
grant insert (addressee) on public.friendships to authenticated;
grant update (status) on public.friendships to authenticated;

grant select, delete on public.likes to authenticated;
grant insert (entry_id) on public.likes to authenticated;

grant select, delete on public.comments to authenticated;
grant insert (entry_id, body) on public.comments to authenticated;

grant select, delete on public.recommendations to authenticated;
grant insert (to_user, work_id, note) on public.recommendations to authenticated;
grant update (dismissed) on public.recommendations to authenticated;

revoke all on function public.are_friends(uuid, uuid)  from public, anon;
revoke all on function public.can_see_entry(uuid)      from public, anon;
revoke all on function public.handle_new_user()        from public, anon, authenticated;
grant execute on function public.are_friends(uuid, uuid) to authenticated;
grant execute on function public.can_see_entry(uuid)     to authenticated;

-- =====================================================================
-- Admin-Bereich: Melden, Moderieren, Sperren, Zahlen, Zitate
-- Admin wird man NUR über den SQL Editor (siehe Anleitung), nie über die App.
-- =====================================================================

-- ---------- Meldungen von Nutzern ----------
create table public.reports (
  id          uuid primary key default gen_random_uuid(),
  reporter    uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  entry_id    uuid references public.entries(id) on delete set null,
  comment_id  uuid references public.comments(id) on delete set null,
  profile_id  uuid references public.profiles(id) on delete set null,
  reason      text not null check (reason in ('spam', 'beleidigung', 'spoiler', 'unpassend', 'anderes')),
  note        text check (char_length(note) <= 500),
  status      text not null default 'open' check (status in ('open', 'done', 'dismissed')),
  handled_by  uuid references public.profiles(id) on delete set null,
  handled_at  timestamptz,
  created_at  timestamptz not null default now(),
  check (num_nonnulls(entry_id, comment_id, profile_id) <= 1),   -- höchstens ein Ziel
  check (reporter <> profile_id)
);
create index reports_open_idx on public.reports (status, created_at);
-- dasselbe nicht mehrfach melden
create unique index reports_once_entry   on public.reports (reporter, entry_id)   where entry_id   is not null;
create unique index reports_once_comment on public.reports (reporter, comment_id) where comment_id is not null;
create unique index reports_once_profile on public.reports (reporter, profile_id) where profile_id is not null;

-- ---------- Protokoll: was die Admins getan haben ----------
create table public.admin_log (
  id          bigint generated always as identity primary key,
  admin_id    uuid references public.profiles(id) on delete set null,
  action      text not null,
  target      text,
  detail      text,
  created_at  timestamptz not null default now()
);

-- ---------- Zitate für den Startbildschirm (ohne Code pflegbar) ----------
create table public.quotes (
  id          bigint generated always as identity primary key,
  body        text not null check (char_length(body) between 1 and 300),
  source      text not null default '' check (char_length(source) <= 150),
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

-- ---------- Hinweis-Banner im Feed (z. B. „Neu: Games-Suche“) ----------
create table public.notices (
  id          bigint generated always as identity primary key,
  body        text not null check (char_length(body) between 1 and 300),
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

-- ---------- Hilfsfunktionen ----------
create or replace function public.is_admin()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'admin');
$$;

create or replace function public.is_banned()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.profiles where id = auth.uid() and banned_until > now());
$$;

-- Die App meldet beim Öffnen „bin da“ (für die Zahl der aktiven Nutzer)
create or replace function public.touch_last_seen()
returns void
language sql volatile security definer set search_path = ''
as $$
  update public.profiles set last_seen_at = now()
  where id = auth.uid() and last_seen_at < now() - interval '10 minutes';
$$;

-- Person sperren oder entsperren.
--   days = null → für immer, days = 0 → entsperren, sonst Anzahl Tage
create or replace function public.admin_ban_user(target uuid, days int, reason text default '')
returns void
language plpgsql volatile security definer set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'Nur für Admins'; end if;
  if target = auth.uid() then raise exception 'Du kannst dich nicht selbst sperren'; end if;
  if exists (select 1 from public.profiles where id = target and role = 'admin') then
    raise exception 'Admins können nicht gesperrt werden';
  end if;
  if days is not null and (days < 0 or days > 3650) then raise exception 'Ungültige Dauer'; end if;

  update public.profiles
     set banned_until = case when days is null then 'infinity'::timestamptz
                             when days = 0     then null
                             else now() + make_interval(days => days) end
   where id = target;
  if not found then raise exception 'Person nicht gefunden'; end if;

  insert into public.admin_log (admin_id, action, target, detail)
  values (auth.uid(),
          case when days = 0 then 'entsperrt' when days is null then 'für immer gesperrt' else 'gesperrt ' || days || ' Tage' end,
          target::text, left(coalesce(reason, ''), 300));
end;
$$;

-- Meldung erledigen: Inhalt löschen (ja/nein) und optional die Person sperren
--   ban_days: -1 = nicht sperren, null = für immer, sonst Tage
create or replace function public.admin_resolve_report(rid uuid, delete_content boolean, ban_days int default -1)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  r      public.reports;
  author uuid;
begin
  if not public.is_admin() then raise exception 'Nur für Admins'; end if;
  select * into r from public.reports where id = rid for update;
  if not found then raise exception 'Meldung nicht gefunden'; end if;

  -- Wer hat den gemeldeten Inhalt verfasst?
  author := coalesce(
    (select user_id from public.comments where id = r.comment_id),
    (select user_id from public.entries  where id = r.entry_id),
    r.profile_id);

  if delete_content then
    if r.comment_id is not null then delete from public.comments where id = r.comment_id; end if;
    if r.entry_id   is not null then delete from public.entries  where id = r.entry_id;   end if;
    if r.profile_id is not null then
      update public.profiles set bio = '', display_name = 'gesperrt' where id = r.profile_id and role <> 'admin';
    end if;
  end if;

  if ban_days is distinct from -1 and author is not null then
    perform public.admin_ban_user(author, ban_days, 'Meldung: ' || r.reason);
  end if;

  -- alle offenen Meldungen zum selben Inhalt mit erledigen
  update public.reports
     set status = case when delete_content or ban_days is distinct from -1 then 'done' else 'dismissed' end,
         handled_by = auth.uid(), handled_at = now()
   where status = 'open'
     and (id = rid
          or (r.comment_id is not null and comment_id = r.comment_id)
          or (r.entry_id   is not null and entry_id   = r.entry_id)
          or (r.profile_id is not null and profile_id = r.profile_id));

  insert into public.admin_log (admin_id, action, target, detail)
  values (auth.uid(),
          case when delete_content then 'Meldung: Inhalt gelöscht' else 'Meldung: ignoriert' end,
          rid::text, r.reason);
end;
$$;

-- Offene Meldungen mit Inhalt und Verfasser:in – für die Admin-Liste
create or replace function public.admin_open_reports()
returns table (
  report_id uuid, created_at timestamptz, reason text, note text, kind text,
  content text, author_id uuid, author_name text, author_banned boolean,
  reporter_name text, same_target_count bigint
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'Nur für Admins'; end if;
  return query
  select r.id, r.created_at, r.reason, r.note,
         case when r.comment_id is not null then 'Kommentar'
              when r.entry_id   is not null then 'Review'
              when r.profile_id is not null then 'Profil'
              else 'gelöscht' end,
         coalesce(c.body, e.review, w.title, p_t.display_name || ' – ' || p_t.bio, '(Inhalt nicht mehr vorhanden)'),
         a.id, a.display_name, coalesce(a.banned_until > now(), false),
         rp.display_name,
         (select count(*) from public.reports r2
           where r2.status = 'open'
             and (r2.comment_id = r.comment_id or r2.entry_id = r.entry_id or r2.profile_id = r.profile_id))
  from public.reports r
  left join public.comments c   on c.id = r.comment_id
  left join public.entries  e   on e.id = r.entry_id
  left join public.works    w   on w.id = e.work_id
  left join public.profiles p_t on p_t.id = r.profile_id
  left join public.profiles a   on a.id = coalesce(c.user_id, e.user_id, r.profile_id)
  left join public.profiles rp  on rp.id = r.reporter
  where r.status = 'open'
  order by r.created_at;
end;
$$;

-- Die wichtigsten Zahlen auf einen Blick (passend zu den Kriterien des 90-Tage-Tests)
create or replace function public.admin_stats()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare res jsonb;
begin
  if not public.is_admin() then raise exception 'Nur für Admins'; end if;
  select jsonb_build_object(
    'nutzer_total',        (select count(*) from public.profiles),
    'neu_7_tage',          (select count(*) from public.profiles where created_at > now() - interval '7 days'),
    'aktiv_heute',         (select count(*) from public.profiles where last_seen_at > now() - interval '1 day'),
    'aktiv_30_tage',       (select count(*) from public.profiles where last_seen_at > now() - interval '30 days'),
    -- von allen, die seit mind. 30 Tagen dabei sind: Anteil, der nach Tag 30 noch kam
    'treue_30_tage_prozent', (select round(100.0 * count(*) filter (where last_seen_at >= created_at + interval '30 days')
                                         / nullif(count(*), 0), 1)
                              from public.profiles where created_at < now() - interval '30 days'),
    'mit_freund_prozent',  (select round(100.0 * count(*) filter (where exists (
                                 select 1 from public.friendships f
                                 where f.status = 'accepted' and p.id in (f.requester, f.addressee)))
                               / nullif(count(*), 0), 1) from public.profiles p),
    'eintraege_total',     (select count(*) from public.entries),
    'reviews_7_tage',      (select count(*) from public.entries where review is not null and updated_at > now() - interval '7 days'),
    'kommentare_7_tage',   (select count(*) from public.comments where created_at > now() - interval '7 days'),
    'likes_7_tage',        (select count(*) from public.likes where created_at > now() - interval '7 days'),
    'offene_meldungen',    (select count(*) from public.reports where status = 'open'),
    'gesperrt',            (select count(*) from public.profiles where banned_until > now()),
    'anmeldungen_pro_woche', (select coalesce(jsonb_agg(jsonb_build_object('woche', w, 'anzahl', n) order by w), '[]'::jsonb)
                              from (select date_trunc('week', created_at)::date as w, count(*) as n
                                    from public.profiles
                                    where created_at > now() - interval '12 weeks'
                                    group by 1) x)
  ) into res;
  return res;
end;
$$;

-- ---------- Sicherheitsregeln für den Admin-Bereich ----------
alter table public.reports   enable row level security;
alter table public.admin_log enable row level security;
alter table public.quotes    enable row level security;
alter table public.notices   enable row level security;

-- Melden darf jede angemeldete, nicht gesperrte Person; sehen nur eigene Meldungen, Admins alle
create policy "Melden" on public.reports for insert to authenticated
  with check (reporter = (select auth.uid()) and status = 'open'
              and num_nonnulls(entry_id, comment_id, profile_id) = 1
              and (entry_id is null or public.can_see_entry(entry_id))
              and (comment_id is null or exists (select 1 from public.comments c where c.id = comment_id)));
create policy "Meldungen sehen" on public.reports for select to authenticated
  using (reporter = (select auth.uid()) or public.is_admin());

create policy "Protokoll sehen" on public.admin_log for select to authenticated using (public.is_admin());

-- Zitate und Hinweise: alle sehen die aktiven (Zitate auch vor dem Login), Admins pflegen sie
create policy "Zitate sehen (Gäste)" on public.quotes for select to anon using (active);
create policy "Zitate sehen"    on public.quotes  for select to authenticated using (active or public.is_admin());
create policy "Zitate pflegen"  on public.quotes  for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "Hinweise sehen"  on public.notices for select to authenticated using (active or public.is_admin());
create policy "Hinweise pflegen" on public.notices for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Admins sehen und löschen alles, was gemeldet werden kann, und korrigieren Werke
create policy "Admin sieht Einträge"    on public.entries  for select to authenticated using (public.is_admin());
create policy "Admin löscht Einträge"   on public.entries  for delete to authenticated using (public.is_admin());
create policy "Admin sieht Kommentare"  on public.comments for select to authenticated using (public.is_admin());
create policy "Admin löscht Kommentare" on public.comments for delete to authenticated using (public.is_admin());
create policy "Admin korrigiert Werke"  on public.works    for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "Admin löscht Werke"      on public.works    for delete to authenticated using (public.is_admin());

-- Gesperrte Personen können lesen, aber nichts Neues schreiben
create policy "Gesperrt: kein Eintrag"     on public.entries         as restrictive for insert to authenticated with check (not public.is_banned());
create policy "Gesperrt: keine Änderung"   on public.entries         as restrictive for update to authenticated using (not public.is_banned());
create policy "Gesperrt: kein Kommentar"   on public.comments        as restrictive for insert to authenticated with check (not public.is_banned());
create policy "Gesperrt: kein Like"        on public.likes           as restrictive for insert to authenticated with check (not public.is_banned());
create policy "Gesperrt: keine Anfrage"    on public.friendships     as restrictive for insert to authenticated with check (not public.is_banned());
create policy "Gesperrt: keine Empfehlung" on public.recommendations as restrictive for insert to authenticated with check (not public.is_banned());
create policy "Gesperrt: kein Werk"        on public.works           as restrictive for insert to authenticated with check (not public.is_banned());
create policy "Gesperrt: kein Profiltext"  on public.profiles        as restrictive for update to authenticated using (not public.is_banned());
create policy "Gesperrt: keine Meldung"    on public.reports         as restrictive for insert to authenticated with check (not public.is_banned());

-- ---------- Freigaben ----------
grant usage on schema public to anon;
grant select, insert, update, delete on public.quotes, public.notices to authenticated;
grant select (id, body, source, active) on public.quotes to anon;
grant select on public.reports to authenticated;
grant insert (entry_id, comment_id, profile_id, reason, note) on public.reports to authenticated;
grant select on public.admin_log to authenticated;
grant update (title, year, creator, cover_url, seasons) on public.works to authenticated;
grant delete on public.works to authenticated;

revoke all on function public.is_admin()                               from public, anon;
revoke all on function public.is_banned()                              from public, anon;
revoke all on function public.touch_last_seen()                        from public, anon;
revoke all on function public.admin_ban_user(uuid, int, text)          from public, anon;
revoke all on function public.admin_resolve_report(uuid, boolean, int) from public, anon;
revoke all on function public.admin_open_reports()                     from public, anon;
revoke all on function public.admin_stats()                            from public, anon;
grant execute on function public.is_admin(), public.is_banned(), public.touch_last_seen(),
  public.admin_ban_user(uuid, int, text), public.admin_resolve_report(uuid, boolean, int),
  public.admin_open_reports(), public.admin_stats() to authenticated;

-- ---------- Startzitate (gemeinfrei bzw. sehr kurz; später im Admin-Bereich änderbar) ----------
insert into public.quotes (body, source) values
  ('Alles, was wir sehen oder scheinen, ist nur ein Traum in einem Traum.', 'Edgar Allan Poe'),
  ('Ein Buch muss die Axt sein für das gefrorene Meer in uns.', 'Franz Kafka'),
  ('Die ganze Welt ist eine Bühne.', 'William Shakespeare, Wie es euch gefällt'),
  ('Es ist nichts schrecklicher als eine tätige Unwissenheit.', 'Johann Wolfgang von Goethe'),
  ('Der Mensch ist nur da ganz Mensch, wo er spielt.', 'Friedrich Schiller');

-- PlotPals: Eigenes Konto löschen (Recht auf Löschung, DSG/DSGVO)
-- Löscht den Login und über "on delete cascade" alle Einträge, Kommentare, Daumen,
-- Freundschaften, Empfehlungen und Meldungen der Person.
create or replace function public.delete_my_account()
returns void
language plpgsql volatile security definer set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  delete from auth.users where id = auth.uid();
end;
$$;
revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;

-- =====================================================================
-- Live-Updates (neue Likes, Kommentare, Anfragen erscheinen sofort)
-- =====================================================================
alter publication supabase_realtime add table
  public.entries, public.likes, public.comments, public.friendships, public.recommendations, public.reports;

-- ---------- Geteilte Cover (siehe 08_shared_cover.sql) ----------
create or replace function public.set_work_cover(p_work bigint, p_url text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'Nicht angemeldet'; end if;
  if public.is_banned() then raise exception 'Konto gesperrt'; end if;
  if p_url is null or p_url !~ ('^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/covers/' || uid::text || '/[A-Za-z0-9._-]+\.jpg$') then raise exception 'Ungültiges Bild'; end if;
  if not exists (select 1 from public.entries where work_id = p_work and user_id = uid) then raise exception 'Titel nicht in deiner Bibliothek'; end if;
  update public.works set cover_url = p_url, cover_by = uid
   where id = p_work and (cover_url is null or cover_url = '' or cover_url like 'https://covers.openlibrary.org/b/isbn/%' or cover_by = uid);
  return found;
end $$;
revoke all on function public.set_work_cover(bigint, text) from public, anon;
grant execute on function public.set_work_cover(bigint, text) to authenticated;

create or replace function public.admin_clear_work_cover(p_work bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Nur für Admins'; end if;
  update public.works set cover_url = null, cover_by = null where id = p_work and cover_by is not null;
  insert into public.admin_log (admin_id, action, target, detail) values (auth.uid(), 'Cover entfernt', p_work::text, '');
end $$;
revoke all on function public.admin_clear_work_cover(bigint) from public, anon;
grant execute on function public.admin_clear_work_cover(bigint) to authenticated;

-- ---------- Laufzeit, Seiten, Folgendatum (siehe 09_stats.sql) ----------
alter table public.works add column if not exists runtime int check (runtime between 1 and 6000);
alter table public.works add column if not exists pages int check (pages between 1 and 20000);
alter table public.episode_ratings add column if not exists watched_on date;
alter table public.episode_ratings alter column watched_on set default current_date;

create or replace function public.set_work_stats(p_work bigint, p_runtime int, p_pages int)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  if not exists (select 1 from public.entries where work_id = p_work and user_id = auth.uid()) then return; end if;
  update public.works
     set runtime = coalesce(runtime, case when p_runtime between 1 and 6000 then p_runtime end),
         pages   = coalesce(pages,   case when p_pages between 1 and 20000 then p_pages end)
   where id = p_work;
end $$;
revoke all on function public.set_work_stats(bigint, int, int) from public, anon;
grant execute on function public.set_work_stats(bigint, int, int) to authenticated;

-- ---------- Eigene Spielzeit bei Games (siehe 10_playtime.sql) ----------
alter table public.entries add column if not exists playtime_min int check (playtime_min between 1 and 600000);
grant insert (playtime_min), update (playtime_min) on public.entries to authenticated;

-- ---------- Lesefortschritt (siehe 11_progress.sql) ----------
alter table public.entries add column if not exists progress_page int check (progress_page between 0 and 20000);
grant insert (progress_page), update (progress_page) on public.entries to authenticated;

-- ---------- Profilbild (siehe 12_avatar.sql) ----------
alter table public.profiles add column if not exists avatar_url text check (avatar_url is null or avatar_url ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/covers/[0-9a-f-]+/[A-Za-z0-9._-]+\.jpg$');
grant update (avatar_url) on public.profiles to authenticated;
-- PlotPals 13: Reaktionen, Jahresziele, eigene Listen, Neuigkeiten-Glocke
-- Kann gefahrlos mehrmals ausgeführt werden.

-- ---------- Reaktionen: Emoji statt nur Daumen ----------
alter table public.likes add column if not exists emoji text not null default '👍';
alter table public.likes drop constraint if exists likes_emoji_check;
alter table public.likes add constraint likes_emoji_check check (emoji in ('👍','❤️','😂','😮','😢','🔥'));
grant insert (entry_id, emoji) on public.likes to authenticated;

-- ---------- Jahresziele und "zuletzt gelesen" für die Glocke ----------
alter table public.profiles add column if not exists goals jsonb not null default '{}'::jsonb;
alter table public.profiles drop constraint if exists profiles_goals_check;
alter table public.profiles add constraint profiles_goals_check check (jsonb_typeof(goals) = 'object' and pg_column_size(goals) < 2000);
alter table public.profiles add column if not exists notif_seen_at timestamptz not null default now();
grant update (goals, notif_seen_at) on public.profiles to authenticated;

-- ---------- Eigene Listen ----------
create table if not exists public.lists (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  title       text not null check (char_length(trim(title)) between 1 and 80),
  description text not null default '' check (char_length(description) <= 500),
  is_public   boolean not null default true,
  ranked      boolean not null default false,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists lists_user_idx on public.lists (user_id, updated_at desc);

create table if not exists public.list_items (
  list_id   uuid not null references public.lists(id) on delete cascade,
  work_id   bigint not null references public.works(id) on delete cascade,
  position  int not null default 0,
  note      text check (char_length(note) <= 300),
  added_at  timestamptz not null default now(),
  primary key (list_id, work_id)
);

alter table public.lists enable row level security;
alter table public.list_items enable row level security;

create or replace function public.can_see_list(lid uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.lists l where l.id = lid
    and (l.user_id = (select auth.uid()) or (l.is_public and public.are_friends(l.user_id, (select auth.uid())))));
$$;
create or replace function public.owns_list(lid uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.lists l where l.id = lid and l.user_id = (select auth.uid()));
$$;
revoke all on function public.can_see_list(uuid) from public, anon;
revoke all on function public.owns_list(uuid) from public, anon;
grant execute on function public.can_see_list(uuid) to authenticated;
grant execute on function public.owns_list(uuid) to authenticated;

drop policy if exists "Listen sehen" on public.lists;
drop policy if exists "Liste anlegen" on public.lists;
drop policy if exists "Liste bearbeiten" on public.lists;
drop policy if exists "Liste löschen" on public.lists;
drop policy if exists "Gesperrt: keine Liste" on public.lists;
create policy "Listen sehen" on public.lists for select to authenticated
  using (user_id = (select auth.uid()) or (is_public and public.are_friends(user_id, (select auth.uid()))));
create policy "Liste anlegen" on public.lists for insert to authenticated with check (user_id = (select auth.uid()));
create policy "Liste bearbeiten" on public.lists for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Liste löschen" on public.lists for delete to authenticated using (user_id = (select auth.uid()));
create policy "Gesperrt: keine Liste" on public.lists as restrictive for insert to authenticated with check (not public.is_banned());

drop policy if exists "Listeneinträge sehen" on public.list_items;
drop policy if exists "Listeneinträge pflegen" on public.list_items;
create policy "Listeneinträge sehen" on public.list_items for select to authenticated using (public.can_see_list(list_id));
create policy "Listeneinträge pflegen" on public.list_items for all to authenticated
  using (public.owns_list(list_id)) with check (public.owns_list(list_id) and not public.is_banned());

grant select, delete on public.lists to authenticated;
grant insert (title, description, is_public, ranked) on public.lists to authenticated;
grant update (title, description, is_public, ranked, updated_at) on public.lists to authenticated;
grant select, delete on public.list_items to authenticated;
grant insert (list_id, work_id, position, note) on public.list_items to authenticated;
grant update (position, note) on public.list_items to authenticated;

-- ---------- Neuigkeiten: Reaktionen und Kommentare auf meine Einträge ----------
create or replace function public.my_activity(p_limit int default 40)
returns table (kind text, actor uuid, entry_id uuid, work_id bigint, body text, emoji text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select * from (
    select 'like'::text, l.user_id, l.entry_id, e.work_id, null::text, l.emoji, l.created_at
      from public.likes l join public.entries e on e.id = l.entry_id
      where e.user_id = (select auth.uid()) and l.user_id <> (select auth.uid())
    union all
    select 'comment'::text, c.user_id, c.entry_id, e.work_id, left(c.body, 200), null::text, c.created_at
      from public.comments c join public.entries e on e.id = c.entry_id
      where e.user_id = (select auth.uid()) and c.user_id <> (select auth.uid())
    union all
    -- Antworten: jemand kommentiert dort, wo ich auch kommentiert habe
    select 'reply'::text, c.user_id, c.entry_id, e.work_id, left(c.body, 200), null::text, c.created_at
      from public.comments c join public.entries e on e.id = c.entry_id
      where e.user_id <> (select auth.uid()) and c.user_id <> (select auth.uid())
        and exists (select 1 from public.comments m where m.entry_id = c.entry_id and m.user_id = (select auth.uid()) and m.created_at < c.created_at)
  ) a
  order by 7 desc
  limit least(greatest(p_limit, 1), 100);
$$;
revoke all on function public.my_activity(int) from public, anon;
grant execute on function public.my_activity(int) to authenticated;
-- PlotPals 14: Community-Korrekturen (falscher Film/Serie beim Import)
-- Kann gefahrlos mehrmals ausgeführt werden.
create table if not exists public.work_fixes (
  from_work  bigint not null references public.works(id) on delete cascade,
  to_work    bigint not null references public.works(id) on delete cascade,
  user_id    uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (from_work, user_id),
  check (from_work <> to_work)
);
create index if not exists work_fixes_to_idx on public.work_fixes (to_work);
alter table public.work_fixes enable row level security;

drop policy if exists "Korrekturen sehen" on public.work_fixes;
drop policy if exists "Korrektur melden" on public.work_fixes;
drop policy if exists "Eigene Korrektur löschen" on public.work_fixes;
drop policy if exists "Gesperrt: keine Korrektur" on public.work_fixes;
create policy "Korrekturen sehen" on public.work_fixes for select to authenticated using (true);
create policy "Korrektur melden" on public.work_fixes for insert to authenticated
  with check (user_id = (select auth.uid())
    and exists (select 1 from public.works a join public.works b on a.type = b.type
                where a.id = from_work and b.id = to_work and a.type in ('film','serie') and b.source = 'tmdb'));
create policy "Eigene Korrektur löschen" on public.work_fixes for delete to authenticated
  using (user_id = (select auth.uid()) or public.is_admin());
create policy "Gesperrt: keine Korrektur" on public.work_fixes as restrictive for insert to authenticated with check (not public.is_banned());

grant select, delete on public.work_fixes to authenticated;
grant insert (from_work, to_work) on public.work_fixes to authenticated;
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
-- PlotPals 16: Nutzer blockieren
-- Kann gefahrlos mehrmals ausgeführt werden.
create table if not exists public.blocks (
  blocker    uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  blocked    uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker, blocked),
  check (blocker <> blocked)
);
create index if not exists blocks_blocked_idx on public.blocks (blocked);
alter table public.blocks enable row level security;
drop policy if exists "Eigene Blockierungen sehen" on public.blocks;
drop policy if exists "Blockieren" on public.blocks;
drop policy if exists "Blockierung aufheben" on public.blocks;
create policy "Eigene Blockierungen sehen" on public.blocks for select to authenticated using (blocker = (select auth.uid()));
create policy "Blockieren" on public.blocks for insert to authenticated with check (blocker = (select auth.uid()));
create policy "Blockierung aufheben" on public.blocks for delete to authenticated using (blocker = (select auth.uid()));
grant select, delete on public.blocks to authenticated;
grant insert (blocked) on public.blocks to authenticated;

-- Gibt es zwischen a und b eine Blockierung (egal in welche Richtung)?
create or replace function public.blocked_pair(a uuid, b uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select a is not null and b is not null and a <> b and exists (
    select 1 from public.blocks k where (k.blocker = a and k.blocked = b) or (k.blocker = b and k.blocked = a));
$$;
revoke all on function public.blocked_pair(uuid, uuid) from public, anon;
grant execute on function public.blocked_pair(uuid, uuid) to authenticated;

-- Beim Blockieren: Freundschaft und offene Empfehlungen zwischen beiden entfernen
create or replace function public.on_block()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from public.friendships f
   where (f.requester = new.blocker and f.addressee = new.blocked) or (f.requester = new.blocked and f.addressee = new.blocker);
  delete from public.recommendations r
   where (r.from_user = new.blocker and r.to_user = new.blocked) or (r.from_user = new.blocked and r.to_user = new.blocker);
  return new;
end $$;
drop trigger if exists blocks_after_insert on public.blocks;
create trigger blocks_after_insert after insert on public.blocks for each row execute function public.on_block();
revoke all on function public.on_block() from public, anon, authenticated;

-- Sichtbarkeit: Einträge, Kommentare, Reaktionen, Listen zwischen blockierten Personen ausblenden
create or replace function public.can_see_entry(eid uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
    from public.entries e
    join public.profiles p on p.id = e.user_id
    where e.id = eid
      and (
        e.user_id = auth.uid()
        or ((e.is_public and e.status <> 'watchlist')
            or (e.status = 'watchlist' and p.share_watchlist and public.are_friends(e.user_id, auth.uid())))
           and not public.blocked_pair(e.user_id, auth.uid())
      )
  );
$$;

drop policy if exists "Blockiert: Einträge" on public.entries;
create policy "Blockiert: Einträge" on public.entries as restrictive for select to authenticated
  using (user_id = (select auth.uid()) or not public.blocked_pair(user_id, (select auth.uid())));
drop policy if exists "Blockiert: Kommentare sehen" on public.comments;
create policy "Blockiert: Kommentare sehen" on public.comments as restrictive for select to authenticated
  using (user_id = (select auth.uid()) or not public.blocked_pair(user_id, (select auth.uid())));
drop policy if exists "Blockiert: Kommentieren" on public.comments;
create policy "Blockiert: Kommentieren" on public.comments as restrictive for insert to authenticated
  with check (not exists (select 1 from public.entries e where e.id = entry_id and public.blocked_pair(e.user_id, (select auth.uid()))));
drop policy if exists "Blockiert: Reaktionen sehen" on public.likes;
create policy "Blockiert: Reaktionen sehen" on public.likes as restrictive for select to authenticated
  using (user_id = (select auth.uid()) or not public.blocked_pair(user_id, (select auth.uid())));
drop policy if exists "Blockiert: Reagieren" on public.likes;
create policy "Blockiert: Reagieren" on public.likes as restrictive for insert to authenticated
  with check (not exists (select 1 from public.entries e where e.id = entry_id and public.blocked_pair(e.user_id, (select auth.uid()))));
drop policy if exists "Blockiert: Empfehlen" on public.recommendations;
create policy "Blockiert: Empfehlen" on public.recommendations as restrictive for insert to authenticated
  with check (not public.blocked_pair(to_user, (select auth.uid())));
drop policy if exists "Blockiert: Anfrage" on public.friendships;
create policy "Blockiert: Anfrage" on public.friendships as restrictive for insert to authenticated
  with check (not public.blocked_pair(addressee, (select auth.uid())));
drop policy if exists "Blockiert: Listen" on public.lists;
create policy "Blockiert: Listen" on public.lists as restrictive for select to authenticated
  using (user_id = (select auth.uid()) or not public.blocked_pair(user_id, (select auth.uid())));

-- ===== 17_rewatch.sql =====
-- 17: Nochmal gesehen / gelesen / gespielt
-- Weitere Daten, an denen ein Titel erneut beendet wurde (das erste Datum bleibt in finished_on).
alter table public.entries add column if not exists rewatches date[] not null default '{}';
alter table public.entries drop constraint if exists entries_rewatches_max;
alter table public.entries add constraint entries_rewatches_max check (cardinality(rewatches) <= 200);
grant insert (rewatches), update (rewatches) on public.entries to authenticated;

-- ===== 18_media.sql =====
-- 18: Welche Medien jemand festhält (Film, Serie, Buch, Game). Leer = alle.
alter table public.profiles add column if not exists media text[];
alter table public.profiles drop constraint if exists profiles_media_ok;
alter table public.profiles add constraint profiles_media_ok check (media is null or (cardinality(media) between 1 and 4 and media <@ array['film','serie','buch','game']::text[]));
grant update (media) on public.profiles to authenticated;
notify pgrst, 'reload schema';

-- ===== 19_privacy.sql =====
-- 19: Beiträge aus den Neuigkeiten ausblenden + privates Profil
alter table public.entries add column if not exists feed_hidden boolean not null default false;
grant insert (feed_hidden), update (feed_hidden) on public.entries to authenticated;
alter table public.profiles add column if not exists is_private boolean not null default false;
grant update (is_private) on public.profiles to authenticated;

-- true, wenn owner ein privates Profil hat und der Betrachter weder owner noch befreundet ist
create or replace function public.private_hidden(owner uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select owner is distinct from auth.uid()
     and exists (select 1 from public.profiles p where p.id = owner and p.is_private)
     and not public.are_friends(owner, auth.uid());
$$;
revoke all on function public.private_hidden(uuid) from public, anon;
grant execute on function public.private_hidden(uuid) to authenticated;

drop policy if exists "Privat: Einträge" on public.entries;
create policy "Privat: Einträge" on public.entries as restrictive for select to authenticated
  using (not public.private_hidden(user_id));
drop policy if exists "Privat: Listen" on public.lists;
create policy "Privat: Listen" on public.lists as restrictive for select to authenticated
  using (not public.private_hidden(user_id));

create or replace function public.can_see_entry(eid uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
    from public.entries e
    join public.profiles p on p.id = e.user_id
    where e.id = eid
      and (
        e.user_id = auth.uid()
        or ((e.is_public and e.status <> 'watchlist')
            or (e.status = 'watchlist' and p.share_watchlist and public.are_friends(e.user_id, auth.uid())))
           and not public.blocked_pair(e.user_id, auth.uid())
           and not (p.is_private and not public.are_friends(e.user_id, auth.uid()))
      )
  );
$$;
notify pgrst, 'reload schema';
-- PlotPals 20: Antworten auf Kommentare und @-Erwähnungen
alter table public.comments add column if not exists parent_id uuid references public.comments(id) on delete cascade;
create index if not exists comments_parent_idx on public.comments (parent_id);
grant insert (entry_id, body, parent_id) on public.comments to authenticated;

-- Antwort muss zum selben Beitrag gehören; Antworten auf Antworten hängen am Ursprungskommentar (nur eine Ebene)
create or replace function public.comment_parent_check() returns trigger
language plpgsql security definer set search_path = '' as $$
declare p_entry uuid; p_parent uuid;
begin
  if new.parent_id is null then return new; end if;
  select entry_id, parent_id into p_entry, p_parent from public.comments where id = new.parent_id;
  if p_entry is null or p_entry <> new.entry_id then raise exception 'Antwort gehört nicht zu diesem Beitrag'; end if;
  if p_parent is not null then new.parent_id := p_parent; end if;
  return new;
end $$;
revoke all on function public.comment_parent_check() from public, anon, authenticated;
drop trigger if exists comment_parent_check on public.comments;
create trigger comment_parent_check before insert on public.comments for each row execute function public.comment_parent_check();

-- Neuigkeiten: zusätzlich «antwortet dir» und «hat dich erwähnt»
create or replace function public.mentions_me(body text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select body ~* ('(^|[^a-z0-9_.])@' || replace(p.username, '.', '\.') || '($|[^a-z0-9_.]|\.($|[^a-z0-9_]))')
                   from public.profiles p where p.id = (select auth.uid()) and p.username is not null), false);
$$;
revoke all on function public.mentions_me(text) from public, anon;
grant execute on function public.mentions_me(text) to authenticated;

create or replace function public.my_activity(p_limit int default 40)
returns table (kind text, actor uuid, entry_id uuid, work_id bigint, body text, emoji text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select * from (
    select 'like'::text, l.user_id, l.entry_id, e.work_id, null::text, l.emoji, l.created_at
      from public.likes l join public.entries e on e.id = l.entry_id
      where e.user_id = (select auth.uid()) and l.user_id <> (select auth.uid())
    union all
    select k.kind, k.user_id, k.entry_id, k.work_id, left(k.body, 200), null::text, k.created_at from (
      select c.user_id, c.entry_id, e.work_id, c.body, c.created_at,
        case
          when pc.user_id = (select auth.uid()) then 'answer'
          when public.mentions_me(c.body) and public.can_see_entry(c.entry_id) then 'mention'
          when e.user_id = (select auth.uid()) then 'comment'
          when exists (select 1 from public.comments m where m.entry_id = c.entry_id and m.user_id = (select auth.uid()) and m.created_at < c.created_at) then 'reply'
        end as kind
      from public.comments c
      join public.entries e on e.id = c.entry_id
      left join public.comments pc on pc.id = c.parent_id
      where c.user_id <> (select auth.uid())
    ) k where k.kind is not null
  ) a
  order by 7 desc
  limit least(greatest(p_limit, 1), 100);
$$;
revoke all on function public.my_activity(int) from public, anon;
grant execute on function public.my_activity(int) to authenticated;

notify pgrst, 'reload schema';
-- PlotPals 21: Sicherheits-Härtung (aus dem Audit vom 18.12.2026)
-- Wiederholt ausführbar. Löscht keine Daten, erstellt keine Tabellen neu.
-- WICHTIG: zuerst die App-Version 5.39 (oder neuer) online haben, dann dieses SQL ausführen.

-- ---------------------------------------------------------------------------
-- 1) Profile: andere sehen nur noch die öffentlichen Spalten
--    Vorher konnte jeder angemeldete Nutzer bei allen Profilen auch role,
--    banned_until, last_seen_at, goals, notif_seen_at und media abfragen.
-- ---------------------------------------------------------------------------
revoke select on public.profiles from authenticated;
revoke select on public.profiles from anon;
grant select (id, username, display_name, bio, avatar_url, share_watchlist, is_private, created_at)
  on public.profiles to authenticated;

-- Das eigene Profil (inkl. Rolle, Sperre, Ziele, Einstellungen) gibt es nur über diese Funktion
create or replace function public.my_profile()
returns setof public.profiles
language sql stable security definer set search_path = '' as $$
  select * from public.profiles where id = (select auth.uid());
$$;
revoke all on function public.my_profile() from public, anon;
grant execute on function public.my_profile() to authenticated;

-- ---------------------------------------------------------------------------
-- 2) Gesperrte Nutzer: auch Ändern von Listen, Listeneinträgen, Freundschaften
--    und Folgen-/Staffelbewertungen verhindern. Eigene Daten LÖSCHEN bleibt erlaubt.
-- ---------------------------------------------------------------------------
drop policy if exists "Gesperrt: Liste ändern" on public.lists;
create policy "Gesperrt: Liste ändern" on public.lists as restrictive for update to authenticated
  using (not public.is_banned()) with check (not public.is_banned());

drop policy if exists "Gesperrt: Listeneintrag" on public.list_items;
create policy "Gesperrt: Listeneintrag" on public.list_items as restrictive for insert to authenticated
  with check (not public.is_banned());
drop policy if exists "Gesperrt: Listeneintrag ändern" on public.list_items;
create policy "Gesperrt: Listeneintrag ändern" on public.list_items as restrictive for update to authenticated
  using (not public.is_banned()) with check (not public.is_banned());

drop policy if exists "Gesperrt: Anfrage beantworten" on public.friendships;
create policy "Gesperrt: Anfrage beantworten" on public.friendships as restrictive for update to authenticated
  using (not public.is_banned()) with check (not public.is_banned());

drop policy if exists "Gesperrt: Folgen" on public.episode_ratings;
create policy "Gesperrt: Folgen" on public.episode_ratings as restrictive for insert to authenticated
  with check (not public.is_banned());
drop policy if exists "Gesperrt: Folgen ändern" on public.episode_ratings;
create policy "Gesperrt: Folgen ändern" on public.episode_ratings as restrictive for update to authenticated
  using (not public.is_banned()) with check (not public.is_banned());

drop policy if exists "Gesperrt: Staffeln" on public.season_ratings;
create policy "Gesperrt: Staffeln" on public.season_ratings as restrictive for insert to authenticated
  with check (not public.is_banned());
drop policy if exists "Gesperrt: Staffeln ändern" on public.season_ratings;
create policy "Gesperrt: Staffeln ändern" on public.season_ratings as restrictive for update to authenticated
  using (not public.is_banned()) with check (not public.is_banned());

drop policy if exists "Gesperrt: Empfehlung ändern" on public.recommendations;
create policy "Gesperrt: Empfehlung ändern" on public.recommendations as restrictive for update to authenticated
  using (not public.is_banned()) with check (not public.is_banned());

-- ---------------------------------------------------------------------------
-- 3) Blockieren: Neuigkeiten (my_activity) zeigen nichts mehr von blockierten Personen.
--    Vorher hat erst die App diese Meldungen ausgefiltert, die Datenbank lieferte sie noch.
-- ---------------------------------------------------------------------------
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
      select c.user_id, c.entry_id, e.work_id, c.body, c.created_at,
        case
          when pc.user_id = (select auth.uid()) then 'answer'
          when public.mentions_me(c.body) and public.can_see_entry(c.entry_id) then 'mention'
          when e.user_id = (select auth.uid()) then 'comment'
          when exists (select 1 from public.comments m where m.entry_id = c.entry_id and m.user_id = (select auth.uid()) and m.created_at < c.created_at) then 'reply'
        end as kind
      from public.comments c
      join public.entries e on e.id = c.entry_id
      left join public.comments pc on pc.id = c.parent_id
      where c.user_id <> (select auth.uid())
        and not public.blocked_pair((select auth.uid()), c.user_id)
        and not public.blocked_pair((select auth.uid()), e.user_id)
    ) k where k.kind is not null
  ) a
  order by 7 desc
  limit least(greatest(p_limit, 1), 100);
$$;
revoke all on function public.my_activity(int) from public, anon;
grant execute on function public.my_activity(int) to authenticated;

-- ---------------------------------------------------------------------------
-- 4) Spam-Schutz: Obergrenzen pro Nutzer (gelten nicht für Admins)
-- ---------------------------------------------------------------------------
create or replace function public.rate_limit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare uid uuid := (select auth.uid()); n int; lim int := TG_ARGV[1]::int; win interval := TG_ARGV[2]::interval; col text := TG_ARGV[0];
begin
  if uid is null or public.is_admin() then return new; end if;
  execute format('select count(*) from %I.%I where %I = $1 and created_at > now() - $2', TG_TABLE_SCHEMA, TG_TABLE_NAME, col)
    into n using uid, win;
  if n >= lim then raise exception 'Zu viele Aktionen in kurzer Zeit. Bitte warte einen Moment.' using errcode = 'P0001'; end if;
  return new;
end $$;
revoke all on function public.rate_limit() from public, anon, authenticated;

drop trigger if exists rl_comments on public.comments;
create trigger rl_comments before insert on public.comments for each row execute function public.rate_limit('user_id', '30', '10 minutes');
drop trigger if exists rl_reports on public.reports;
create trigger rl_reports before insert on public.reports for each row execute function public.rate_limit('reporter', '20', '1 day');
drop trigger if exists rl_friendships on public.friendships;
create trigger rl_friendships before insert on public.friendships for each row execute function public.rate_limit('requester', '40', '1 day');
drop trigger if exists rl_recommendations on public.recommendations;
create trigger rl_recommendations before insert on public.recommendations for each row execute function public.rate_limit('from_user', '60', '1 day');

-- ---------------------------------------------------------------------------
-- 5) Aufräumen: Trigger-Funktion muss niemand direkt aufrufen können
-- ---------------------------------------------------------------------------
revoke all on function public.touch_updated_at() from public, anon, authenticated;

notify pgrst, 'reload schema';
-- PlotPals 22: Jahreswechsel-Schnappschuss
-- Merkt sich pro Eintrag den Stand am Jahresende (Seiten bzw. Spielminuten),
-- damit Seiten und Stunden fair auf zwei Jahre verteilt werden.
-- Wiederholt ausführbar, löscht keine Daten.
alter table public.entries add column if not exists year_carry jsonb;
alter table public.entries drop constraint if exists entries_year_carry_check;
alter table public.entries add constraint entries_year_carry_check
  check (year_carry is null or (jsonb_typeof(year_carry) = 'object' and length(year_carry::text) <= 2000));
grant insert (year_carry), update (year_carry) on public.entries to authenticated;
notify pgrst, 'reload schema';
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
-- 24: Importierte Titel, die man jetzt wirklich schaut, dürfen in die Neuigkeiten
-- Erlaubt nur das Ändern der eigenen Markierung «importiert». Ändert und löscht keine Daten.
grant update (imported) on public.entries to authenticated;
notify pgrst, 'reload schema';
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
-- 26: Jahreswechsel ohne Feed-Flut
-- Merkt sich die App nur den Stand vom Jahresende, bleibt das Datum des Eintrags gleich.
-- Sonst stünden am 1. Januar alle laufenden Bücher und Games wieder zuoberst in den Neuigkeiten.
-- Ändert und löscht keine Daten.
create or replace function public.touch_updated_at()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if to_jsonb(new) -> 'year_carry' is distinct from to_jsonb(old) -> 'year_carry'
     and to_jsonb(new) - 'year_carry' - 'updated_at' = to_jsonb(old) - 'year_carry' - 'updated_at' then
    new.updated_at := old.updated_at;
  else
    new.updated_at := now();
  end if;
  return new;
end;
$$;
revoke all on function public.touch_updated_at() from public, anon, authenticated;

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
