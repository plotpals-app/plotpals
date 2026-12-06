alter table public.profiles add column if not exists avatar_url text check (avatar_url is null or avatar_url ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/covers/[0-9a-f-]+/[A-Za-z0-9._-]+\.jpg$');
grant update (avatar_url) on public.profiles to authenticated;
