-- P0 Migration: Tenant-scoped composite primary keys, same-user foreign keys,
-- and financial validation CHECK constraints.
-- Run after auditing existing rows; aborts cleanly if any cross-user or invalid rows exist.

begin;

-- 1. Pre-flight audit (fail loudly rather than silently deleting user data)
do $$
declare
  bad_count bigint;
begin
  select count(*) into bad_count
  from public.transactions t
  left join public.accounts a on a.id = t.account_id and a.user_id = t.user_id
  where a.id is null;
  if bad_count > 0 then
    raise exception 'Audit failed: % transaction(s) reference missing or cross-user account_id', bad_count;
  end if;

  select count(*) into bad_count
  from public.transactions t
  left join public.salary_cycles c on c.id = t.cycle_id and c.user_id = t.user_id
  where t.cycle_id is not null and c.id is null;
  if bad_count > 0 then
    raise exception 'Audit failed: % transaction(s) reference missing or cross-user cycle_id', bad_count;
  end if;

  select count(*) into bad_count
  from public.transactions t
  left join public.categories c on c.id = t.category_id and c.user_id = t.user_id
  where t.category_id is not null and c.id is null;
  if bad_count > 0 then
    raise exception 'Audit failed: % transaction(s) reference missing or cross-user category_id', bad_count;
  end if;

  select count(*) into bad_count
  from public.payee_rules r
  left join public.categories c on c.id = r.category_id and c.user_id = r.user_id
  where r.category_id is not null and c.id is null;
  if bad_count > 0 then
    raise exception 'Audit failed: % payee_rule(s) reference missing or cross-user category_id', bad_count;
  end if;

  select count(*) into bad_count
  from public.friend_loans f
  left join public.accounts a on a.id = f.account_id and a.user_id = f.user_id
  where f.account_id is not null and a.id is null;
  if bad_count > 0 then
    raise exception 'Audit failed: % friend_loan(s) reference missing or cross-user account_id', bad_count;
  end if;

  select count(*) into bad_count
  from public.user_settings s
  left join public.accounts a on a.id = s.default_upi_account_id and a.user_id = s.user_id
  where s.default_upi_account_id is not null and a.id is null;
  if bad_count > 0 then
    raise exception 'Audit failed: % user_settings row(s) reference missing or cross-user default_upi_account_id', bad_count;
  end if;
end $$;

-- 2. Drop legacy single-column FKs on transactions before replacing PKs
alter table public.transactions drop constraint if exists transactions_account_id_fkey;
alter table public.transactions drop constraint if exists transactions_cycle_id_fkey;

-- 3. Migrate user-owned tables to composite PRIMARY KEY (user_id, id)
do $$
declare
  tbl text;
begin
  foreach tbl in array array[
    'accounts', 'salary_cycles', 'categories', 'payee_rules',
    'transactions', 'recurring_bills', 'friend_loans', 'feature_usage_daily'
  ] loop
    execute format('alter table public.%I drop constraint if exists %I', tbl, tbl || '_pkey');
    execute format('alter table public.%I add primary key (user_id, id)', tbl);
  end loop;
end $$;

-- 4. Add tenant-scoped composite foreign keys
alter table public.transactions
  drop constraint if exists transactions_user_account_fkey,
  add constraint transactions_user_account_fkey
    foreign key (user_id, account_id) references public.accounts(user_id, id),
  drop constraint if exists transactions_user_cycle_fkey,
  add constraint transactions_user_cycle_fkey
    foreign key (user_id, cycle_id) references public.salary_cycles(user_id, id),
  drop constraint if exists transactions_user_category_fkey,
  add constraint transactions_user_category_fkey
    foreign key (user_id, category_id) references public.categories(user_id, id);

alter table public.payee_rules
  drop constraint if exists payee_rules_user_category_fkey,
  add constraint payee_rules_user_category_fkey
    foreign key (user_id, category_id) references public.categories(user_id, id);

alter table public.friend_loans
  drop constraint if exists friend_loans_user_account_fkey,
  add constraint friend_loans_user_account_fkey
    foreign key (user_id, account_id) references public.accounts(user_id, id);

alter table public.user_settings
  drop constraint if exists user_settings_default_upi_account_fkey,
  add constraint user_settings_default_upi_account_fkey
    foreign key (user_id, default_upi_account_id) references public.accounts(user_id, id);

-- 5. Add financial & enum validation CHECK constraints
alter table public.salary_cycles
  drop constraint if exists salary_cycles_nonneg_salary,
  add constraint salary_cycles_nonneg_salary check (salary_amount_paise >= 0),
  drop constraint if exists salary_cycles_nonneg_goal,
  add constraint salary_cycles_nonneg_goal check (savings_goal_paise >= 0),
  drop constraint if exists salary_cycles_valid_dates,
  add constraint salary_cycles_valid_dates check (expected_end_date >= start_date);

alter table public.categories
  drop constraint if exists categories_valid_bucket,
  add constraint categories_valid_bucket check (bucket in ('need', 'want', 'saving', 'income'));

alter table public.payee_rules
  drop constraint if exists payee_rules_valid_bucket,
  add constraint payee_rules_valid_bucket check (bucket in ('need', 'want', 'saving', 'income'));

alter table public.transactions
  drop constraint if exists transactions_valid_type,
  add constraint transactions_valid_type check (type in ('debit', 'credit', 'transfer')),
  drop constraint if exists transactions_pos_amount,
  add constraint transactions_pos_amount check (amount_paise > 0),
  drop constraint if exists transactions_valid_bucket,
  add constraint transactions_valid_bucket check (bucket is null or bucket in ('need', 'want', 'saving', 'income')),
  drop constraint if exists transactions_valid_source,
  add constraint transactions_valid_source check (source in ('manual', 'sms', 'gpay', 'phonepe', 'paytm', 'upi_notif'));

alter table public.recurring_bills
  drop constraint if exists recurring_bills_pos_amount,
  add constraint recurring_bills_pos_amount check (expected_amount_paise > 0),
  drop constraint if exists recurring_bills_valid_cadence,
  add constraint recurring_bills_valid_cadence check (cadence in ('weekly', 'monthly', 'yearly'));

alter table public.friend_loans
  drop constraint if exists friend_loans_valid_direction,
  add constraint friend_loans_valid_direction check (direction in ('lent', 'borrowed')),
  drop constraint if exists friend_loans_pos_amount,
  add constraint friend_loans_pos_amount check (amount_paise > 0);

alter table public.feature_usage_daily
  drop constraint if exists feature_usage_nonneg_count,
  add constraint feature_usage_nonneg_count check (tap_count >= 0);

alter table public.capture_health
  drop constraint if exists capture_health_nonneg_counts,
  add constraint capture_health_nonneg_counts check (parsed_count >= 0 and unreadable_count >= 0);

commit;
