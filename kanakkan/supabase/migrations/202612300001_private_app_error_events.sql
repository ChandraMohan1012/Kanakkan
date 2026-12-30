create table public.app_error_events (
  user_id uuid not null references auth.users(id) on delete cascade,
  id uuid not null,
  occurred_at timestamptz not null,
  received_at timestamptz not null default now(),
  operation text not null check (operation ~ '^[a-zA-Z0-9_.-]{1,64}$'),
  screen text not null check (screen ~ '^[a-zA-Z0-9_.-]{1,64}$'),
  lifecycle text not null check (length(lifecycle)<=20),
  build text not null check (length(build)<=64),
  error_class text not null check (length(error_class)<=96),
  frames jsonb not null check (jsonb_typeof(frames)='array' and jsonb_array_length(frames)<=8 and octet_length(frames::text)<=4096),
  actions jsonb not null check (jsonb_typeof(actions)='array' and jsonb_array_length(actions)<=20 and octet_length(actions::text)<=4096),
  resolved boolean not null default false,
  primary key(user_id,id)
);
create index app_error_events_recent on public.app_error_events(user_id,occurred_at desc);
alter table public.app_error_events enable row level security;
revoke all on public.app_error_events from public,anon,authenticated;
grant select,insert(user_id,id,occurred_at,operation,screen,lifecycle,build,error_class,frames,actions),update(resolved) on public.app_error_events to authenticated;
create policy own_error_read on public.app_error_events for select to authenticated using ((select auth.uid())=user_id);
create policy own_error_insert on public.app_error_events for insert to authenticated with check ((select auth.uid())=user_id);
create policy own_error_status on public.app_error_events for update to authenticated using ((select auth.uid())=user_id) with check ((select auth.uid())=user_id);