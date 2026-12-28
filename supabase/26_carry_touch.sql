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
