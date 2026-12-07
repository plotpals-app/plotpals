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
