# Kanakkan

An offline-first, privacy-focused personal finance, UPI ledger & salary-cycle tracker built for Indian users, paired with a standalone **Kanakkan CFO Lab** (`kanakkan_model`).

## Architecture Overview

- **`kanakkan/` (Flutter Mobile App):**
  - **Local-First Persistence:** SQLite via Drift (`Schema v4`) stores accounts, salary cycles, transactions, learned payee rules, recurring bills, and friend loans on-device.
  - **Dual Automated Capture (Android):**
    - Native Kotlin `SmsReceiver` & `SmsInboxScanner` for bank SMS alerts.
    - Native `UpiNotificationListener` for GPay, PhonePe, Paytm, BHIM, CRED, and major Indian bank app notifications.
    - Cross-source deduplication & payee-rule auto-tagging.
  - **Cloud Backup & Multi-Device Restore:** Supabase Auth + PostgreSQL with strict per-user Row-Level Security (RLS).
  - **Material 3 UI:** Deep Teal (`#0F766E`), Soft Mint, and Warm Charcoal Dark/Light themes with Plus Jakarta Sans & Inter typography.

- **`kanakkan_model/` (Standalone Python CFO & Monitoring Lab):**
  - **ML Spending Classifier:** TF-IDF + Logistic Regression trained on each authenticated user's real tagged Supabase debits (per-user isolated artifacts under `artifacts/users/<user_id>/`, atomic writes, per-user training lock).
  - **Goal & Wealth Forecaster:** Mode 1 (*Buy a Goal* with RD return & inflation) and Mode 2 (*Grow Wealth* benchmarks + live ETF unit estimates via `yfinance`).
  - **Read-Only Monitor & Audit:** Displays local-date feature usage (`feature_usage_daily`), capture health hints (`capture_health`), and read-only cloud balance/duplicate audits.
  - **Daily Retraining:** Scheduled via `.github/workflows/daily_train.yml` (02:00 AM IST).

## Privacy Model

- **Raw SMS & Notification Payloads Stay On-Device:** Unparsed SMS text and raw notification bodies are processed locally in Kotlin/Dart and are never uploaded to Supabase.
- **Per-User Cloud Isolation:** All Supabase tables enforce RLS (`auth.uid() = user_id`).
- **Privacy-Safe Diagnostics:** Only aggregate parser counts (`parsed_count`, `unreadable_count`), listener timestamps, and daily local-date feature tap counts (`feature_usage_daily`) are synced — zero amounts or payees in telemetry.
- **API Authentication:** `kanakkan_model` endpoints verify Supabase JWT Bearer tokens (or explicit credentials) and isolate model/scorecard files per `user_id`.
