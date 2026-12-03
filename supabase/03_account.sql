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
