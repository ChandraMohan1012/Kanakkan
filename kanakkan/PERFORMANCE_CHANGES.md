# Kanakkan performance changes

The review covered the Flutter sources reachable from main.dart, the CFO dashboard and snapshot queries, and the connected Supabase ledger. The baseline was 2149df8. Request counts below describe code paths. Phone latency has not been benchmarked.

## Database and network calls

| Location | Previous behaviour | Updated behaviour |
|---|---|---|
| ledger_dao.dart, mergeRemoteData | Look up each incoming row separately | Load existing IDs in groups of 400, check conflicts in memory and batch accepted writes for accounts, cycles, categories, rules, transactions, bills and loans. |
| ledger_dao.dart, markBundleSynced and getUnsyncedBundle | Potentially oversized ID lists | Limit ID groups to 400. |
| ledger_dao.dart, applyGroupSplit | Select and update each credit | Read and update each chunk together, excluding deleted credits, repeated IDs and own transfers. |
| ledger_dao.dart, replaceLinks | Separate inserts per person and alias | Deduplicate people, then batch both tables in foreign key order. |
| app_database.dart and completeOnboarding | Individual category and bank inserts | Batch seeds and bank setup writes. |
| supabase_sync_service.dart | Sequential table downloads | Fetch seven independent tables in parallel with one shared revision window. Keep pagination sequential per table. |
| gmail_sync_service.dart | Fetch message details individually | Batch up to 25 details per multipart request. Keep single-message requests and retry transient errors. Partial reads cannot advance the watermark. |
| sms_bridge_service.dart, gmail_sync_service.dart and LedgerDao.importPage | Repeated account, cycle, rule, loan, balance, review and duplicate lookups | Load once per import or bounded ID/time group. Track earlier writes in the same transaction. Process balance-changing writes in order. |

## Indexes

Existing primary, unique, transaction timestamp, account, cycle and cloud revision indexes remain. New cloud indexes are in [the migration](supabase/migrations/20261222150000_kanakkan_visible_ledger_indexes.sql). All seven were checked in the PostgreSQL catalog. The following local indexes install on opening the updated app.

```sql
CREATE INDEX IF NOT EXISTS ix_txn_date ON transactions(is_deleted, timestamp DESC);
CREATE INDEX IF NOT EXISTS ix_txn_balance ON transactions(account_id, source, timestamp DESC);
CREATE INDEX IF NOT EXISTS ix_txn_history ON transactions(account_id, is_deleted, timestamp DESC);
CREATE INDEX IF NOT EXISTS ix_txn_match ON transactions(is_deleted, type, amount_paise, timestamp);
CREATE INDEX IF NOT EXISTS ix_txn_adjustment ON transactions(is_deleted, type, source, payee, timestamp DESC);
CREATE INDEX IF NOT EXISTS ix_txn_link ON transactions(note, is_deleted);
CREATE INDEX IF NOT EXISTS ix_account_list ON accounts(is_deleted, is_active, is_cash DESC, name);
CREATE INDEX IF NOT EXISTS ix_cycle_list ON salary_cycles(is_active, is_deleted, start_date DESC);
CREATE INDEX IF NOT EXISTS ix_category_list ON categories(is_deleted, name);
CREATE INDEX IF NOT EXISTS ix_rule_list ON payee_rules(is_deleted, display_name);
CREATE INDEX IF NOT EXISTS ix_rule_match ON payee_rules(payee_pattern, is_deleted);
CREATE INDEX IF NOT EXISTS ix_bill_list ON recurring_bills(is_deleted, next_due_date);
CREATE INDEX IF NOT EXISTS ix_loan_list ON friend_loans(is_deleted, is_settled, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_loan_match ON friend_loans(is_deleted, is_settled, direction, amount_paise);
CREATE INDEX IF NOT EXISTS ix_sms_list ON unreadable_sms(status, received_at DESC);
CREATE INDEX IF NOT EXISTS ix_sms_match ON unreadable_sms(sender, received_at);
CREATE INDEX IF NOT EXISTS ix_email_list ON email_review_items(owner_scope, status, received_at DESC);
CREATE INDEX IF NOT EXISTS ix_alias_person ON person_aliases(person_id);
CREATE INDEX IF NOT EXISTS ix_accounts_pending ON accounts(is_synced);
CREATE INDEX IF NOT EXISTS ix_salary_cycles_pending ON salary_cycles(is_synced);
CREATE INDEX IF NOT EXISTS ix_categories_pending ON categories(is_synced, is_system);
CREATE INDEX IF NOT EXISTS ix_payee_rules_pending ON payee_rules(is_synced);
CREATE INDEX IF NOT EXISTS ix_recurring_bills_pending ON recurring_bills(is_synced);
CREATE INDEX IF NOT EXISTS ix_friend_loans_pending ON friend_loans(is_synced);
CREATE INDEX IF NOT EXISTS ix_transactions_pending ON transactions(is_synced);
```

Payee substring search runs in memory. Its normalized labels refresh with the transaction stream. A leading-wildcard substring on a note cannot rely on a normal B-tree for that substring. Account and source narrow the balance lookup. Additional indexes use disk and add write cost.

## UI and caching

- App shell and onboarding reuse the settings provider. Drift streams update on local edits and cloud merges. The recent list derives from the full transaction stream. Static navigation destinations remain constant. Light and dark themes are built once.
- Settings show provisional profile, bank, default UPI and email preference changes. Theme writes are serialized. Errors remove pending values and show a message.
- Transaction adds and edits, bills, categories and salary forms show pending rows. Financial totals, analytics and cloud sync only use committed data. Salary and its credit share a database transaction.
- Transfer matching, financial confirmations, onboarding, sign-in and consent still require completion. Cloud sync failure leaves a committed local edit available for retry.
- No likes feature or below-fold image requests were found in the inspected Flutter screens or CFO HTML. Existing icons and the painted splash do not download list images.

## Device checks

1. Sign in with the existing account and restore the ledger. Check accounts and history before editing.
2. Switch themes and relaunch. Test failed writes on a test account and confirm previous values return.
3. Search a payee, rename it and search again. Check recent history after syncing.
4. Test a multi-message Gmail preview and repeat the scan. Verify that a partial failure keeps the previous cursor.
5. Run flutter analyze and flutter test. The performance tests exercise 805 incoming rows, idempotent replay and import rollback. The optimistic state test checks independent pending edits.
