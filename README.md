# Kanakkan

[Project overview](https://chandramohanr.pages.dev/projects/kanakkan/) · [Android app](kanakkan/) · [CFO dashboard](kanakkan/kanakkan_model/)

Kanakkan answers a question between paydays. **How much can I spend before my next salary arrives?** The Android app tracks cash, bank transactions and budgets locally. A separate FastAPI dashboard helps review spending tags and compare goal and wealth forecasts.

## Choose the right checkout

This guide targets `fix/supabase-hardening`. This branch contains Gmail import, the diagnostics queue and a nested dashboard directory.

~~~bash
git clone --branch fix/supabase-hardening https://github.com/ChandraMohan1012/Kanakkan.git
cd Kanakkan
~~~

## Follow a transaction

1. Configure a cash wallet and bank account with test balances.
2. Record an expense or review an imported bank alert. Check the account, amount and time before classifying the debit.
3. Use the salary-cycle totals to plan the next few days. Treat transfers between your own accounts separately from spending.
4. With sync configured, sign in to the CFO dashboard to review model predictions against your own tags.

## Android setup

Install Flutter and the Android SDK. Use a physical Android phone for device authentication and message capture tests. Run commands from the repository root unless a step says otherwise.

~~~bash
cd kanakkan
flutter doctor
flutter pub get
flutter devices
flutter run
~~~

[The sync service](kanakkan/lib/data/remote/supabase_sync_service.dart) reads `SUPABASE_URL` and `SUPABASE_ANON_KEY` at build time. To use another development project, pass both as Flutter defines. Only client-safe keys belong in the app.

### Optional Gmail import

Configure the Android OAuth client for your package and signing certificate. Enable Gmail API access and configure the Gmail read-only scope. From `kanakkan/`, replace the placeholder below with the **Web OAuth client ID**.

~~~bash
flutter run --dart-define=GOOGLE_WEB_CLIENT_ID=YOUR_WEB_CLIENT_ID
~~~

The [provider](kanakkan/lib/providers/ledger_providers.dart) reads the define by name. Keep the literal key `GOOGLE_WEB_CLIENT_ID` in Dart. Use a full rebuild after changing native Android code or build defines.

### Error history

Check the [private events migration](kanakkan/supabase/migrations/202612300001_private_app_error_events.sql) against the target Supabase project before applying it. Skip it if already applied. The app attaches diagnostics to the signed-in session. When an upload fails, events can remain queued locally.

Open **Monitor & Audit → Error history** to review the operation, screen and time. The [API](kanakkan/kanakkan_model/app.py) exposes `GET /api/diagnostics` and `PATCH /api/diagnostics/{event_id}`. Test with a non-production account and confirm another account cannot access its events.

## CFO dashboard

Start a fresh Bash terminal in the repository root. Use Python 3.12. If you already have a local `.env`, keep it and compare variable names with [the template](kanakkan/kanakkan_model/.env.example).

~~~bash
cd kanakkan/kanakkan_model
python -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
test -f .env || cp .env.example .env
~~~

On Windows use `.\.venv\Scripts\Activate.ps1` to activate the environment. Set `SUPABASE_URL` and `SUPABASE_ANON_KEY` in the backend environment. For local model files set `CFO_MODEL_STORAGE=local`. For private cloud artifacts configure `CFO_MODEL_STORAGE=supabase`, `CFO_STORAGE_SECRET_KEY` and `CFO_MODEL_KEY` on the server. Keep `ALLOW_ENV_CREDS=false` for interactive login.

~~~bash
python -m uvicorn app:app --host 127.0.0.1 --port 8000 --env-file .env
~~~

Check [service health](http://127.0.0.1:8000/health), then open [the dashboard](http://127.0.0.1:8000/). A healthy server alone does not verify authenticated sync or model storage.

## Tests and automation

Run these checks from the repository root.

~~~bash
node kanakkan/test/dashboard_security.cjs
python -m compileall -q kanakkan/kanakkan_model/app.py kanakkan/kanakkan_model/train.py kanakkan/kanakkan_model/model_store.py
cd kanakkan
flutter analyze
flutter test
flutter build apk --debug
~~~

[Daily training](.github/workflows/daily_train.yml) declares a 20:30 UTC schedule (02:00 IST the following day). Check the default branch and Actions run history to confirm execution. The workflow reads `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_EMAIL`, `SUPABASE_PASSWORD`, `CFO_STORAGE_SECRET_KEY` and `CFO_MODEL_KEY` from repository secrets.

Keep personal transaction exports, message bodies, OAuth tokens and model keys out of commits, screenshots and bug reports.
