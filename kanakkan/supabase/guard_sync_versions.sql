-- Run once in Supabase SQL Editor. Existing RLS rules continue to apply.
begin;
create or replace function public.kanakkan_guard_version()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  -- PostgreSQL holds the row lock here, including for an upsert.
  if new.updated_at < old.updated_at then
    raise exception using errcode = 'K0001', message = 'Newer ledger version available';
  end if;
  -- Drift stores whole seconds. For ties the last accepted write wins.
  return new;
end;
$$;
do $$
declare
  tbl text;
begin
  foreach tbl in array array['accounts','salary_cycles','categories','payee_rules',
    'transactions','recurring_bills','friend_loans','user_settings'] loop
    execute format('drop trigger if exists kanakkan_guard_version on public.%I',tbl);
    execute format('create trigger kanakkan_guard_version before update on public.%I
      for each row execute function public.kanakkan_guard_version()',tbl);
  end loop;
end;
$$;
commit;
