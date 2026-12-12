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
