set local lock_timeout = '3s';
create index if not exists kanakkan_accounts_visible on public.accounts (user_id, is_deleted);
create index if not exists kanakkan_salary_cycles_visible on public.salary_cycles (user_id, is_deleted);
create index if not exists kanakkan_categories_visible on public.categories (user_id, is_deleted);
create index if not exists kanakkan_payee_rules_visible on public.payee_rules (user_id, is_deleted);
create index if not exists kanakkan_recurring_bills_visible on public.recurring_bills (user_id, is_deleted);
create index if not exists kanakkan_friend_loans_visible on public.friend_loans (user_id, is_deleted);
create index if not exists kanakkan_transactions_visible on public.transactions (user_id, is_deleted, "timestamp" desc);
