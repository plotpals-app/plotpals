alter table public.works add column if not exists cover_by uuid references public.profiles(id) on delete set null;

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
