-- Applied to live Kanakkan database. Requires existing owner-scoped schema.
begin;
revoke execute on function public.rls_auto_enable() from public, anon, authenticated;
create index if not exists transactions_user_account_idx on public.transactions(user_id,account_id);
create index if not exists transactions_user_category_idx on public.transactions(user_id,category_id);
create index if not exists transactions_user_cycle_idx on public.transactions(user_id,cycle_id);
create index if not exists friend_loans_user_account_idx on public.friend_loans(user_id,account_id);
create index if not exists payee_rules_user_category_idx on public.payee_rules(user_id,category_id);
create index if not exists user_settings_user_account_idx on public.user_settings(user_id,default_upi_account_id);
commit;
