# Kanakkan review · 16 December 2026

Local main was clean and matched [GitHub main at review time](https://github.com/ChandraMohan1012/Kanakkan/commit/0fb38f7ac949feda7469b7292818df5134cb098c). The attached review describes this same commit. The changes below are local.

## Release checks

| Area | Evidence and next action |
| --- | --- |
| CFO dashboard | In kanakkan_model/app.py, scorecard rows now use textContent. Forecast, monitoring, summary and error templates escape interpolated values. Test in a browser before deployment. |
| Supabase isolation | After the monitoring migration, the supplied live catalog results passed 10/10 checks, including capture_health and feature_usage_daily. All ten tables have RLS enabled and an authenticated ownership policy using auth.uid() = user_id for both USING and WITH CHECK. Cross-account reads and writes still need testing with two dedicated accounts. |
| Server credentials | app.py allows fallback to configured credentials when ALLOW_ENV_CREDS is true. Keep this disabled on shared deployments. The deployed value is unknown. |
| Multi-device writes | The supplied Supabase query results confirm that all eight expected ledger tables have a kanakkan_guard_version BEFORE UPDATE trigger. Stale writes were tested locally. Live two-device behavior remains unverified. |
| Local privacy | SQLite3 Multiple Ciphers encrypts the Drift ledger with a random device-stored key. Device authentication protects the mobile UI. Test upgrades and recovery on dedicated devices. |
| Usage tracking | FeatureUsageTracker.record starts a write before initial disk loading. The file also clears before remote acknowledgement. Serialize initialization and writes and retain pending deltas until acknowledged. |
| CFO reliability | train.py uses process-local locks and an artifacts directory beside the code. Verify durable storage, coordinate concurrent workers and validate split sizes against class count. The CFO dashboard now rotates its session in memory and retries one rejected request. Deploy the dashboard and Python backend together over HTTPS. |

## Rollout and limitations

1. Verify cloud sync and back up unsynced data securely before upgrading. Test an upgrade with a disposable ledger first. Allow free space for a second database file. A plaintext ledger is copied, encrypted, reopened and checked before replacing the original. If decryption fails, retain the file and device key. Clearing app storage or losing the key can make unsynced data unrecoverable.
2. Configure the device screen lock. Android, iOS, macOS and Windows use system authentication. The OS controls which biometrics and fallback credentials it accepts. There is no separate app PIN. Linux has no authentication gate. Test denial, backgrounding, unlocking, device restart and SMS capture on a real phone.
3. The deployed migration is supabase/guard_sync_versions.sql. An older write raises K0001. The app refreshes and retries once. A second conflict leaves pending changes for the next sync. For equal timestamps the last accepted server write wins. Edits during upload are acknowledged only if the local snapshot still matches.
4. Test offline changes and soft deletes on two devices. The policy resolves individual rows by device time. Clock skew and concurrent edits to a shared balance still require reconciliation. It does not combine two independent balance changes or guarantee atomic writes across tables.
5. Deploy kanakkan_model/app.py and supabase_loader.py together. The browser rotates tokens on demand within one minute of expiry, shares a pending refresh and retries a 401 once. Reloading the page requires signing in again. Keep ALLOW_ENV_CREDS disabled on shared deployments.

## Regression results

The optional Supabase model store is implemented locally. Follow [CFO storage setup](CFO_STORAGE.md) before enabling the new workflow. The offline transfer test passed with a real classifier and simulated storage. Live publication and retrieval are pending.

From the Flutter folder, `flutter test --no-pub --reporter expanded --concurrency=1` passed 26 tests, including migration, encrypted reopen, lock behavior and sync snapshots. Flutter analysis found no issues. The following checks also passed.

- `node test/dashboard_security.cjs` uses a simulated DOM and mocked responses for rendering, concurrent refresh and retry limits.
- `uv run --no-project --with-requirements ../kanakkan_model/requirements.txt python test/cfo_refresh.py` tests FastAPI with mocked sessions.
- `node test/sync_guard.cjs` uses embedded PostgreSQL after installing the test dependency listed in that script. It checks eight triggers and exercises older, tied and newer account upserts.

No live financial data, deployed model storage, device beta results or store compliance were verified. The supplied numerical ratings are subjective. This review does not establish release readiness.
