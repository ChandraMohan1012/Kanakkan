-- Creates only missing monitoring tables. Existing objects are left untouched.
begin;
do $migration$
begin
  if to_regclass('public.feature_usage_daily') is null then
    create table public.feature_usage_daily (
      id text primary key,
      user_id uuid not null references auth.users(id) on delete cascade,
      local_date text not null,
      feature_name text not null,
      tap_count integer not null default 0,
      updated_at timestamptz not null default now()
    );

    create index idx_feature_usage_user_date
      on public.feature_usage_daily(user_id, local_date desc);

    alter table public.feature_usage_daily enable row level security;

    create policy "Users manage own feature_usage_daily" on public.feature_usage_daily
      for all to authenticated
      using ((select auth.uid()) = user_id)
      with check ((select auth.uid()) = user_id);
    revoke all on public.feature_usage_daily from public, anon, authenticated;
    grant select, insert, update on public.feature_usage_daily to authenticated;
  end if;
  if to_regclass('public.capture_health') is null then
    create table public.capture_health (
      user_id uuid primary key references auth.users(id) on delete cascade,
      last_synced_at timestamptz,
      sms_permission_granted boolean not null default false,
      notif_listener_enabled boolean not null default false,
      last_listener_bound_at timestamptz,
      last_sms_parsed_at timestamptz,
      last_upi_parsed_at timestamptz,
      parsed_count integer not null default 0,
      unreadable_count integer not null default 0,
      updated_at timestamptz not null default now()
    );

    alter table public.capture_health enable row level security;

    create policy "Users manage own capture_health" on public.capture_health
      for all to authenticated
      using ((select auth.uid()) = user_id)
      with check ((select auth.uid()) = user_id);
    revoke all on public.capture_health from public, anon, authenticated;
    grant select, insert, update on public.capture_health to authenticated;
  end if;
end;
$migration$;
commit;

