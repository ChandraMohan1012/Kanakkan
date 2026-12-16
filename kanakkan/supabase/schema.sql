-- Kanakkan Supabase Schema (Hardened with RLS + indexes)
-- Raw SMS text is intentionally excluded from cloud sync for privacy.

create table if not exists public.accounts (
  id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  name text not null,
  last4 text,
  balance_paise bigint not null default 0,
  is_cash boolean not null default false,
  is_active boolean not null default true,
  updated_at timestamptz not null default now(),
  is_deleted boolean not null default false
);

create table if not exists public.salary_cycles (
  id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  salary_amount_paise bigint not null,
  savings_goal_paise bigint not null default 0,
  start_date timestamptz not null,
  expected_end_date timestamptz not null,
  is_active boolean not null default true,
  updated_at timestamptz not null default now(),
  is_deleted boolean not null default false
);

create table if not exists public.categories (
  id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  name text not null,
  bucket text not null,
  icon_name text not null default 'category',
  is_system boolean not null default false,
  updated_at timestamptz not null default now(),
  is_deleted boolean not null default false
);

create table if not exists public.payee_rules (
  id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  payee_pattern text not null,
  display_name text not null,
  category_id text,
  bucket text not null,
  updated_at timestamptz not null default now(),
  is_deleted boolean not null default false
);

create table if not exists public.transactions (
  id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  account_id text not null references public.accounts(id),
  cycle_id text references public.salary_cycles(id),
  type text not null,
  amount_paise bigint not null,
  payee text not null,
  category_id text,
  bucket text,
  source text not null,
  note text,
  upi_vpa text,
  timestamp timestamptz not null,
  updated_at timestamptz not null default now(),
  is_deleted boolean not null default false
);

create table if not exists public.recurring_bills (
  id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null,
  expected_amount_paise bigint not null,
  cadence text not null,
  next_due_date timestamptz not null,
  is_confirmed boolean not null default true,
  updated_at timestamptz not null default now(),
  is_deleted boolean not null default false
);

create table if not exists public.user_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  user_name text not null default '',
  onboarding_completed boolean not null default false,
  default_upi_account_id text,
  updated_at timestamptz not null default now()
);

create table if not exists public.friend_loans (
  id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  person_name text not null,
  direction text not null,
  amount_paise bigint not null,
  account_id text,
  note text,
  is_settled boolean not null default false,
  created_at timestamptz not null default now(),
  settled_at timestamptz,
  updated_at timestamptz not null default now(),
  is_deleted boolean not null default false
);

-- Indexes for RLS & query performance
create index if not exists idx_accounts_user on public.accounts(user_id);
create index if not exists idx_salary_cycles_user on public.salary_cycles(user_id);
create index if not exists idx_categories_user on public.categories(user_id);
create index if not exists idx_payee_rules_user on public.payee_rules(user_id);
create index if not exists idx_transactions_user_ts on public.transactions(user_id, timestamp desc);
create index if not exists idx_transactions_account on public.transactions(account_id);
create index if not exists idx_transactions_cycle on public.transactions(cycle_id);
create index if not exists idx_recurring_bills_user on public.recurring_bills(user_id);
create index if not exists idx_friend_loans_user on public.friend_loans(user_id);

-- Enable Row Level Security (RLS) on every table
alter table public.accounts enable row level security;
alter table public.salary_cycles enable row level security;
alter table public.categories enable row level security;
alter table public.payee_rules enable row level security;
alter table public.transactions enable row level security;
alter table public.recurring_bills enable row level security;
alter table public.user_settings enable row level security;
alter table public.friend_loans enable row level security;

create policy "Users manage own accounts" on public.accounts
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "Users manage own salary_cycles" on public.salary_cycles
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "Users manage own categories" on public.categories
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "Users manage own payee_rules" on public.payee_rules
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "Users manage own transactions" on public.transactions
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "Users manage own recurring_bills" on public.recurring_bills
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "Users manage own user_settings" on public.user_settings
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "Users manage own friend_loans" on public.friend_loans
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

-- Privacy-safe daily feature usage buckets (phone local date YYYY-MM-DD, no amounts/payees)
create table if not exists public.feature_usage_daily (
  id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  local_date text not null,
  feature_name text not null,
  tap_count integer not null default 0,
  updated_at timestamptz not null default now()
);

create index if not exists idx_feature_usage_user_date
  on public.feature_usage_daily(user_id, local_date desc);

alter table public.feature_usage_daily enable row level security;

create policy "Users manage own feature_usage_daily" on public.feature_usage_daily
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

-- Privacy-safe capture & sync health (aggregate counts + timestamps only, zero raw SMS)
create table if not exists public.capture_health (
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
