begin;
create table public.people (
  user_id uuid not null references auth.users(id) on delete cascade,
  id uuid not null default gen_random_uuid(),
  display_name text not null check (length(trim(display_name)) between 1 and 100),
  sync_rev bigint not null default 0,
  primary key(user_id,id)
);
create table public.person_aliases (
  user_id uuid not null,
  alias_key text not null check (length(alias_key) <= 256 and
    (alias_key like 'name:_%' or alias_key like 'upi:_%')),
  person_id uuid not null,
  is_deleted boolean not null default false,
  sync_rev bigint not null default 0,
  primary key(user_id,alias_key),
  foreign key(user_id,person_id) references public.people(user_id,id)
    on delete cascade
);
create index person_aliases_owner on public.person_aliases(user_id,person_id);
alter table public.people enable row level security;
alter table public.person_aliases enable row level security;
revoke all on public.people,public.person_aliases from public,anon,authenticated;
grant select,insert on public.people to authenticated;
grant select,insert,update on public.person_aliases to authenticated;
create policy own_people on public.people for all to authenticated
 using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy own_aliases on public.person_aliases for all to authenticated
 using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create trigger stamp_people before insert or update on public.people
 for each row execute function public.kanakkan_stamp_rev();
create trigger stamp_aliases before insert or update on public.person_aliases
 for each row execute function public.kanakkan_stamp_rev();

create function public.change_person_link(
 p_anchor text, p_other text, p_label text, p_expected uuid, p_remove boolean
) returns void language plpgsql security invoker set search_path = ''
as $$
declare
 u uuid := auth.uid();
 pid uuid;
 k text;
begin
 if u is null or p_anchor is null or p_other is null or p_remove is null
    or (not p_remove and p_anchor=p_other) then
   raise exception 'Invalid link';
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(u::text,0));
 select person_id into pid from public.person_aliases
   where user_id=u and alias_key=p_anchor and not is_deleted;
 if pid is distinct from p_expected then raise exception 'Refresh profile first'; end if;
 if p_remove then
   update public.person_aliases set is_deleted=true
     where user_id=u and alias_key=p_other and person_id=pid and not is_deleted;
   if not found then raise exception 'Link changed'; end if;
   if (select count(*) from public.person_aliases
       where user_id=u and person_id=pid and not is_deleted)<2 then
     update public.person_aliases set is_deleted=true
       where user_id=u and person_id=pid and not is_deleted;
   end if;
   return;
 end if;
 if pid is null then
   insert into public.people(user_id,display_name) values (u,trim(p_label))
     returning id into pid;
 end if;
 foreach k in array array[p_anchor,p_other] loop
   insert into public.person_aliases as a(user_id,alias_key,person_id)
     values (u,k,pid)
   on conflict(user_id,alias_key) do update
     set person_id=excluded.person_id,is_deleted=false
     where a.is_deleted or a.person_id=excluded.person_id;
   if not found then raise exception 'Already linked elsewhere'; end if;
 end loop;
end $$;

create function public.read_person_links()
returns jsonb language sql stable security invoker set search_path = ''
as $$
 select coalesce(jsonb_agg(jsonb_build_object(
   'owner',p.user_id,'pid',p.id,'label',p.display_name,'key',a.alias_key
 )), '[]'::jsonb)
 from public.people p join public.person_aliases a
 on p.user_id=a.user_id and p.id=a.person_id
 where p.user_id=auth.uid() and not a.is_deleted
$$;
revoke execute on function public.change_person_link(text,text,text,uuid,boolean)
 from public,anon;
revoke execute on function public.read_person_links() from public,anon;
grant execute on function public.change_person_link(text,text,text,uuid,boolean)
 to authenticated;
grant execute on function public.read_person_links() to authenticated;
commit;
