-- Run once in Supabase SQL Editor. Existing RLS rules continue to apply.
begin;
create or replace function public.kanakkan_guard_version()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  old_sec timestamptz := date_trunc('second', old.updated_at);
  new_sec timestamptz := date_trunc('second', new.updated_at);
  old_payload jsonb;
  new_payload jsonb;
begin
  -- Drift stores whole seconds; compare at second precision and check payload on ties
  -- so sub-second truncation on identical retries never causes false K0001 loops.
  if new_sec < old_sec then
    raise exception using errcode = 'K0001', message = 'Newer ledger version available';
  end if;
  if new_sec = old_sec then
    old_payload := to_jsonb(old) - 'updated_at' - 'sync_rev';
    new_payload := to_jsonb(new) - 'updated_at' - 'sync_rev';
    if new_payload is distinct from old_payload then
      raise exception using errcode = 'K0001', message = 'Conflicting ledger version at equal timestamp';
    end if;
    -- Preserve higher-precision server updated_at on idempotent no-op retry.
    if new.updated_at < old.updated_at then
      new.updated_at := old.updated_at;
    end if;
  end if;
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
