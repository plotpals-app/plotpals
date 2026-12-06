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
