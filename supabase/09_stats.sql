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
