![Kanakkan — Offline-first Android app for tracking UPI payments and budgeting between paydays, with a separate Python finance dashboard.](docs/project-cover.svg)

[Project overview](https://chandramohanr.pages.dev/projects/kanakkan/) · [Android app](kanakkan/) · [CFO lab](kanakkan_model/)

Kanakkan helps people answer a practical question between paydays. **How much can I spend before my next salary arrives?** The Android app pairs a UPI ledger with salary-cycle budgets, spending forecasts and savings goals. The Python lab runs separately.

## Start with the Android app

Install Flutter and the Android SDK, then connect a device or start an emulator.

~~~bash
git clone https://github.com/ChandraMohan1012/Kanakkan.git
cd Kanakkan/kanakkan
flutter doctor
flutter pub get
flutter run
~~~

Run the commands in the detailed setup section from the repository root.

## Repository Structure

```text
Kanakkan/
├── .github/
│   └── workflows/
│       └── daily_train.yml        # Automated daily 2:00 AM IST ML model retraining
├── kanakkan/                      # Flutter Android mobile application
│   ├── android/                   # Kotlin SmsReceiver, SmsInboxScanner, UpiNotificationListener, FLAG_SECURE
│   ├── lib/
│   │   ├── core/                  # Material 3 Light/Dark themes, currency utils, device lock, skeletons
│   │   ├── data/
│   │   │   ├── local/             # Encrypted SQLCipher Drift DB (Schema v4), LedgerDao, migration
│   │   │   └── remote/            # Pull-before-push SupabaseSyncService, local-persisted FeatureUsageTracker
│   │   ├── features/              # Splash, Onboarding, Home, Spends, Regulars, Insights, Transactions, Settings
│   │   ├── logic/                 # Salary-cycle Safe/Day, Need/Want/Saving analytics & habit detection
│   │   ├── providers/             # Riverpod reactive providers & ThemeMode persistence
│   │   └── sms/                   # Bank SMS parser, UPI/Bank notification parser & cross-source dedup
│   ├── supabase/                  # PostgreSQL schema (10 RLS tables), sync version triggers & isolation SQL
│   └── test/                      # Flutter unit/widget tests + Node/Python security & sync tests
└── kanakkan_model/                # Standalone Python FastAPI CFO & ML Lab
    ├── app.py                     # FastAPI backend + Split-Screen Login & SaaS Dashboard UI
    ├── train.py                   # Real-data TF-IDF + Logistic Regression trainer (LOO CV / 80-20 split)
    ├── cfo_engine.py              # Mode 1 (Buy a Goal) & Mode 2 (Grow Wealth + yfinance ETF rates)
    ├── model_store.py             # Per-user Fernet-encrypted model & scorecard storage in Supabase Storage
    ├── supabase_loader.py         # JWT / password auth + RLS-scoped snapshot loader
    └── requirements.txt           # Pinned Python dependencies
```

---

## System Architecture

```text
+-----------------------------------------------------------------------+
| ANDROID DEVICE (Offline-First + Biometric/PIN Lock + FLAG_SECURE)     |
|                                                                       |
|  [Bank SMS Receiver & Inbox]   [GPay/PhonePe/Bank Notif Listener]     |
|               \                             /                         |
|                v                           v                          |
|     [SMS & Notification Parsers] -> [Cross-Source Deduplication]      |
|                               |                                       |
|                               v                                       |
|     [Encrypted SQLCipher SQLite (Drift v4)] <-> [Safe/Day Analytics]  |
+-------------------------------+---------------------------------------+
                                |
                                | Pull-Before-Push LWW Sync (JWT + RLS)
                                v
+-----------------------------------------------------------------------+
| SUPABASE CLOUD (PostgreSQL + Private Storage)                         |
|  • 10 RLS-protected tables + BEFORE UPDATE stale-write triggers       |
|  • Private `ai-models` bucket (Fernet-encrypted per-user artifacts)   |
+-------------------------------+---------------------------------------+
                                |
          +---------------------+---------------------+
          v                                           v
+----------------------------------+   +--------------------------------+
| KANAKKAN CFO LAB (FastAPI Web)   |   | GITHUB ACTIONS (Daily 2AM IST) |
|  • Split-screen Login -> Home    |   |  • Runs model_store.py +       |
|  • ML Scorecard & Spend Predict  |   |    train.py on real user data  |
|  • CFO Planner (Goal & Wealth)   |   |  • Uploads encrypted artifact  |
|  • Monitor & Audit (Read-Only)   |   |    per user_id                 |
+----------------------------------+   +--------------------------------+
```

---

## Key Features

### 1. Mobile App (`kanakkan/`)
- **Automated SMS & Notification Capture:** Reads bank debit/credit SMS alerts and UPI/Bank app notifications (Google Pay, PhonePe, Paytm, BHIM, CRED, and major Indian banks) with OTP/promo filtering.
- **Cross-Source Deduplication:** Prevents double-counting when both Bank SMS and UPI notifications arrive for the same payment, while matching `upiVpa` and payee tokens so distinct same-amount payments aren't falsely merged.
- **Incoming Credit Accuracy:** Classifies `"paid you"` / `"sent you"` UPI notifications accurately as credits.
- **Salary Cycle & Safe-to-Spend:** Tracks monthly salary, savings goal, recurring bills, and calculates remaining Safe/Day until the next cycle.
- **Full Ledger Control:**
  - Tap any transaction in Home or Spends to re-tag (`Need` / `Want` / `Saving` / `Friend`), merge duplicates, split group expenses, or **switch Account (`Cash` ↔ `Bank`)** with automatic balance adjustment.
  - Manual entry supports **direct typing of Date (`DD/MM/YYYY`) and Time (`HH:MM` / `AM-PM`)** plus picker icons.
- **Security & Hardening:**
  - Encrypted local SQLite database (`sqlcipher_flutter_libs`) with random key stored in `flutter_secure_storage` and safe copy-and-verify migration.
  - Device biometric / system PIN lock on launch and background return (`local_auth`), plus Android screenshot blocking (`FLAG_SECURE`).
  - Offline sign-out guard preventing silent loss of unsynced transactions.

### 2. Standalone CFO & ML Lab (`kanakkan_model/`)
- **Split-Screen Login & SaaS Home Overview:** Authenticates via Supabase JWT (with in-memory token refresh), displaying KPI cards (`Total Balance`, `Tagged Spend`, `Savings Goal`, `ML Accuracy`), a `Spending Mix` progress bar, `Recent Activity`, and `Account & Alerts`.
- **ML Scorecard & Live Predictor:** Trains TF-IDF + Logistic Regression strictly on each user's real tagged Supabase debits (Leave-One-Out CV for `<30` samples or stratified `80/20` split), reporting Accuracy & Macro F1 with live spend classification.
- **Unified CFO Planner:**
  - **Mode 1 — Buy a Goal:** Calculates timelines for target purchases (Bike, Laptop, Phone) comparing plain saving, RD compounding, inflation, and daily expense cuts.
  - **Mode 2 — Grow Wealth:** Illustrative benchmark comparisons (Savings, FD/RD, Gold/SGB, Nifty 50 SIP) with live indicative ETF unit estimates via `yfinance`.
- **Monitor & Audit (Read-Only):** Inspects phone sync freshness (`last_synced_at`), listener & parser health (`capture_health`), local IST daily feature usage (`feature_usage_daily`), and possible duplicate alerts without mutating mobile data.

---

## Privacy & Security Model

- **Raw SMS & Notification Payloads Stay On-Device:** Unparsed SMS text and notification bodies are processed locally and never uploaded to Supabase.
- **Row-Level Security (RLS) & Version Guards:** Every Supabase table enforces `auth.uid() = user_id` and `BEFORE UPDATE` timestamp guards (`guard_sync_versions.sql`) to prevent stale devices from overwriting newer edits.
- **Per-User Encrypted ML Artifacts:** `model_store.py` packages each user's trained model and scorecard into a Fernet-encrypted payload under `ai-models/<user_id>/` in a private Supabase Storage bucket.
- **API & Dashboard Hardening:** Sliding-window rate limiting on `/api/auth/login`, `/api/train`, and `/api/predict`; `ALLOW_ENV_CREDS` disabled in production; HTML-escaped dynamic rendering (`markup`).

---

## Tech Stack

| Layer | Technology |
|---|---|
| **Mobile Frontend** | Flutter, Dart, Riverpod, Material 3 (`Plus Jakarta Sans` & `Inter`) |
| **Local Database** | SQLite + SQLCipher (`drift`, `sqlcipher_flutter_libs`, `flutter_secure_storage`) |
| **Native Android** | Kotlin (`SmsReceiver`, `SmsInboxScanner`, `UpiNotificationListener`, `FLAG_SECURE`) |
| **Cloud & Auth** | Supabase (Auth, PostgreSQL + RLS, Private Storage) |
| **CFO & ML Backend** | Python 3.12, FastAPI, `scikit-learn` (TF-IDF + Logistic Regression), `cryptography` (Fernet), `yfinance` |
| **Automation** | GitHub Actions (`.github/workflows/daily_train.yml`) |

---

## Setup & Commands

### 1. Flutter Android App (`kanakkan/`)
```powershell
cd kanakkan
flutter pub get
flutter test
flutter build apk --release
```
Output APK: `kanakkan/build/app/outputs/flutter-apk/app-release.apk`

### 2. Kanakkan CFO Lab (`kanakkan_model/`)
Create `.env` from `kanakkan_model/.env.example` with `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `CFO_MODEL_STORAGE=supabase`, `CFO_STORAGE_SECRET_KEY`, `CFO_MODEL_KEY`, and `ALLOW_ENV_CREDS=false`, then run:
```bash
cd kanakkan_model
python -m venv .venv
.venv/bin/pip install -r requirements.txt
.venv/bin/python model_store.py
.venv/bin/uvicorn app:app --host 0.0.0.0 --port 8000
```

### 3. Verification Checks
```powershell
# Flutter unit & integration tests
cd kanakkan; flutter test

# CFO dashboard XSS & token-rotation tests
node kanakkan/test/dashboard_security.cjs

# Python syntax check
py -3 -m py_compile kanakkan_model/app.py kanakkan_model/train.py kanakkan_model/model_store.py kanakkan_model/supabase_loader.py
```

---

## GitHub Actions Daily Retrain

`.github/workflows/daily_train.yml` runs daily at **02:00 AM IST (`30 20 * * *` UTC)** and supports manual triggers (`workflow_dispatch`). Required repository secrets:
- `SUPABASE_URL`
- `SUPABASE_ANON_KEY`
- `SUPABASE_EMAIL`
- `SUPABASE_PASSWORD`
- `CFO_STORAGE_SECRET_KEY`
- `CFO_MODEL_KEY`

---

## Feature Flags (`KANAKKAN_DELTA`)

- **Flag:** `KANAKKAN_DELTA` (compile-time `--dart-define`, defaults to `false`).
- **Enable incremental delta sync:**
  ```powershell
  flutter run --dart-define=KANAKKAN_DELTA=true
  flutter build apk --release --dart-define=KANAKKAN_DELTA=true
  ```
- **Rollback:** Rebuild without `--dart-define=KANAKKAN_DELTA=true` (or pass `--dart-define=KANAKKAN_DELTA=false`) and complete one full pull. Keep `sync_rev` columns, `ledger_sync_clock`, and triggers in Supabase while any client still uses them.
