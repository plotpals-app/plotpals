-- 24: Importierte Titel, die man jetzt wirklich schaut, dürfen in die Neuigkeiten
-- Erlaubt nur das Ändern der eigenen Markierung «importiert». Ändert und löscht keine Daten.
grant update (imported) on public.entries to authenticated;
notify pgrst, 'reload schema';
