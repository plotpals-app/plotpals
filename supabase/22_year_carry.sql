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
