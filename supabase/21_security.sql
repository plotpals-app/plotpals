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
