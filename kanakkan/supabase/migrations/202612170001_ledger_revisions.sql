begin;
create table public.ledger_sync_clock (
  user_id uuid primary key references auth.users(id) on delete cascade,
  rev bigint not null check (rev >= 0)
);
alter table public.ledger_sync_clock enable row level security;
revoke all on public.ledger_sync_clock from public, anon, authenticated;
grant select on public.ledger_sync_clock to authenticated;
create policy read_own_clock on public.ledger_sync_clock
for select to authenticated using ((select auth.uid()) = user_id);

create function public.kanakkan_stamp_rev()
returns trigger language plpgsql security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.user_id is distinct from old.user_id then
    raise exception 'Ledger ownership cannot change';
  end if;
  insert into public.ledger_sync_clock as c(user_id, rev)
  values (new.user_id, 1)
  on conflict (user_id) do update set rev = c.rev + 1
  returning rev into new.sync_rev;
  return new;
end;
$$;
revoke all on function public.kanakkan_stamp_rev()
from public, anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['accounts','salary_cycles','payee_rules',
    'transactions','recurring_bills','friend_loans','categories']
  loop
    execute format('alter table public.%I add column sync_rev bigint not null default 0', t);
    execute format('create index %I on public.%I (user_id,sync_rev,id)',
                   t || '_owner_rev_idx', t);
    execute format('create trigger zz_kanakkan_stamp before insert or update
                    on public.%I for each row
                    execute function public.kanakkan_stamp_rev()', t);
  end loop;
end $$;
commit;
