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
