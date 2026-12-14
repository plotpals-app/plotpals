-- PlotPals 20: Antworten auf Kommentare und @-Erwähnungen
alter table public.comments add column if not exists parent_id uuid references public.comments(id) on delete cascade;
create index if not exists comments_parent_idx on public.comments (parent_id);
grant insert (entry_id, body, parent_id) on public.comments to authenticated;

-- Antwort muss zum selben Beitrag gehören; Antworten auf Antworten hängen am Ursprungskommentar (nur eine Ebene)
create or replace function public.comment_parent_check() returns trigger
language plpgsql security definer set search_path = '' as $$
declare p_entry uuid; p_parent uuid;
begin
  if new.parent_id is null then return new; end if;
  select entry_id, parent_id into p_entry, p_parent from public.comments where id = new.parent_id;
  if p_entry is null or p_entry <> new.entry_id then raise exception 'Antwort gehört nicht zu diesem Beitrag'; end if;
  if p_parent is not null then new.parent_id := p_parent; end if;
  return new;
end $$;
revoke all on function public.comment_parent_check() from public, anon, authenticated;
drop trigger if exists comment_parent_check on public.comments;
create trigger comment_parent_check before insert on public.comments for each row execute function public.comment_parent_check();

-- Neuigkeiten: zusätzlich «antwortet dir» und «hat dich erwähnt»
create or replace function public.mentions_me(body text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select body ~* ('(^|[^a-z0-9_.])@' || replace(p.username, '.', '\.') || '($|[^a-z0-9_.]|\.($|[^a-z0-9_]))')
                   from public.profiles p where p.id = (select auth.uid()) and p.username is not null), false);
$$;
revoke all on function public.mentions_me(text) from public, anon;
grant execute on function public.mentions_me(text) to authenticated;

create or replace function public.my_activity(p_limit int default 40)
returns table (kind text, actor uuid, entry_id uuid, work_id bigint, body text, emoji text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select * from (
    select 'like'::text, l.user_id, l.entry_id, e.work_id, null::text, l.emoji, l.created_at
      from public.likes l join public.entries e on e.id = l.entry_id
      where e.user_id = (select auth.uid()) and l.user_id <> (select auth.uid())
    union all
    select k.kind, k.user_id, k.entry_id, k.work_id, left(k.body, 200), null::text, k.created_at from (
      select c.user_id, c.entry_id, e.work_id, c.body, c.created_at,
        case
          when pc.user_id = (select auth.uid()) then 'answer'
          when public.mentions_me(c.body) and public.can_see_entry(c.entry_id) then 'mention'
          when e.user_id = (select auth.uid()) then 'comment'
          when exists (select 1 from public.comments m where m.entry_id = c.entry_id and m.user_id = (select auth.uid()) and m.created_at < c.created_at) then 'reply'
        end as kind
      from public.comments c
      join public.entries e on e.id = c.entry_id
      left join public.comments pc on pc.id = c.parent_id
      where c.user_id <> (select auth.uid())
    ) k where k.kind is not null
  ) a
  order by 7 desc
  limit least(greatest(p_limit, 1), 100);
$$;
revoke all on function public.my_activity(int) from public, anon;
grant execute on function public.my_activity(int) to authenticated;

notify pgrst, 'reload schema';
