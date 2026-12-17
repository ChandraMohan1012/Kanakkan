"""Kanakkan CFO - Standalone ML Classifier & Goal/Wealth Forecaster Server."""

from __future__ import annotations

import os
import threading
import time
from collections import defaultdict, deque
from datetime import datetime, timedelta, timezone
from typing import Any

import model_store
from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.responses import HTMLResponse, JSONResponse
from supabase_loader import refresh_session
from pydantic import BaseModel

from cfo_engine import (
    fetch_live_benchmarks,
    forecast_goal,
    forecast_wealth_comparison,
)
from supabase_loader import authenticate_user, fetch_real_user_snapshot
from train import build_feature_text, train_and_verify

app = FastAPI(title="Kanakkan CFO", version="1.0.0")


class AuthPayload(BaseModel):
    email: str | None = None
    password: str | None = None


class PredictPayload(BaseModel):
    payee: str
    amount_inr: float
    hour: int = 12
    is_weekend: bool = False
    upi_vpa: str | None = None
    email: str | None = None
    password: str | None = None


class GoalPayload(BaseModel):
    item_name: str = "Bike"
    target_price: float = 150000
    already_saved: float = 0
    monthly_saving: float = 5000
    annual_return_pct: float = 7.0
    annual_inflation_pct: float = 0.0
    extra_daily_cut: float = 50.0


class WealthPayload(BaseModel):
    monthly_saving: float = 5000
    years: int = 5
    initial_amount: float = 0
    custom_sip_pct: float = 12.0
    available_for_units: float = 10000.0


_RATE_LOCK = threading.Lock()
_RATE_BUCKETS: dict[str, deque[float]] = defaultdict(deque)


def _check_rate_limit(scope: str, key: str, max_calls: int, window_sec: int = 60) -> None:
    now = time.monotonic()
    bucket_key = f"{scope}:{key}"
    with _RATE_LOCK:
        q = _RATE_BUCKETS[bucket_key]
        while q and now - q[0] > window_sec:
            q.popleft()
        if len(q) >= max_calls:
            raise HTTPException(
                status_code=429,
                detail="Too many requests. Please wait a minute and try again.",
            )
        q.append(now)


def _extract_bearer(authorization: str | None) -> str | None:
    if not authorization:
        return None
    parts = authorization.strip().split(" ", 1)
    if len(parts) == 2 and parts[0].lower() == "bearer" and parts[1].strip():
        return parts[1].strip()
    return None


def _require_auth_inputs(
    payload: AuthPayload | None, authorization: str | None
) -> tuple[str | None, str | None, str | None]:
    bearer = _extract_bearer(authorization)
    if bearer:
        return bearer, None, None
    email = (payload.email if payload else None) or ""
    password = (payload.password if payload else None) or ""
    email = email.strip()
    if email and password:
        return None, email, password
    if os.getenv("ALLOW_ENV_CREDS", "").lower() == "true":
        return None, None, None
    raise HTTPException(
        status_code=401,
        detail="Authorization Bearer JWT or Supabase email/password required.",
    )


@app.get("/health")
def health() -> dict[str, str]:
    return {"status": "ok", "service": "kanakkan-cfo"}


class RefreshPayload(BaseModel):
    refresh_token: str


def _session_response(session) -> JSONResponse:
    if not session or not session.refresh_token:
        raise PermissionError("Session unavailable")
    return JSONResponse({
        "access_token": session.access_token,
        "refresh_token": session.refresh_token,
        "expires_in": session.expires_in,
        "user_id": session.user.id,
        "email": session.user.email,
    }, headers={"Cache-Control": "no-store"})


@app.post("/api/auth/refresh")
def api_refresh(payload: RefreshPayload, request: Request) -> JSONResponse:
    _check_rate_limit("refresh", request.client.host if request.client else "anon", 30)
    try:
        return _session_response(refresh_session(payload.refresh_token))
    except Exception as exc:
        raise HTTPException(status_code=401, detail="Session expired. Sign in again.") from exc


@app.post("/api/auth/login")
def api_login(payload: AuthPayload, request: Request) -> JSONResponse:
    _check_rate_limit("login", request.client.host if request.client else "anon", 15)
    bearer, email, password = _require_auth_inputs(payload, None)
    try:
        client, _, _, _ = authenticate_user(
            bearer_token=bearer, email=email, password=password
        )
        return _session_response(client.auth.get_session())
    except Exception as exc:
        raise HTTPException(status_code=401, detail="Sign-in failed.") from exc


def _load_artifacts(uid: str):
    try:
        return model_store.load(uid)
    except model_store.StorageError as exc:
        raise HTTPException(status_code=503, detail="Model storage unavailable.") from exc


@app.post("/api/scorecard")
def get_scorecard(
    payload: AuthPayload | None = None,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    bearer, email, password = _require_auth_inputs(payload, authorization)
    try:
        _, uid, _, _ = authenticate_user(
            bearer_token=bearer, email=email, password=password
        )
    except Exception as exc:
        raise HTTPException(status_code=401, detail=str(exc)) from exc
    card, _ = _load_artifacts(uid)
    return card or {"status": "not_trained", "rows": [], "accuracy_pct": None}


@app.post("/api/train")
def api_train(
    request: Request,
    payload: AuthPayload | None = None,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    _check_rate_limit("train", request.client.host if request.client else "anon", 10)
    bearer, email, password = _require_auth_inputs(payload, authorization)
    try:
        return train_and_verify(email=email, password=password, bearer_token=bearer)
    except model_store.StorageError as exc:
        raise HTTPException(status_code=503, detail="Cannot save model.") from exc
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@app.post("/api/snapshot")
def api_snapshot(
    payload: AuthPayload | None = None,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    bearer, email, password = _require_auth_inputs(payload, authorization)
    try:
        snap = fetch_real_user_snapshot(
            email=email, password=password, bearer_token=bearer
        )
        total_balance_inr = round(
            sum(int(a.get("balance_paise", 0)) for a in snap.accounts) / 100.0, 2
        )
        active_cycles = [c for c in snap.salary_cycles if c.get("is_active")]
        cycle = active_cycles[0] if active_cycles else (snap.salary_cycles[0] if snap.salary_cycles else None)
        salary_inr = round(int(cycle["salary_amount_paise"]) / 100.0, 2) if cycle else 0.0
        goal_inr = round(int(cycle["savings_goal_paise"]) / 100.0, 2) if cycle else 0.0
        saving_txns_inr = round(
            sum(
                int(t.get("amount_paise", 0))
                for t in snap.transactions
                if t.get("type") == "debit" and t.get("bucket") == "saving"
            )
            / 100.0,
            2,
        )
        return {
            "email": snap.email,
            "accounts_count": len(snap.accounts),
            "transactions_count": len(snap.transactions),
            "total_balance_inr": total_balance_inr,
            "salary_inr": salary_inr,
            "savings_goal_inr": goal_inr,
            "allocated_saving_inr": saving_txns_inr,
        }
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@app.post("/api/predict")
def api_predict(
    payload: PredictPayload,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    _check_rate_limit("predict", request.client.host if request.client else "anon", 60)
    bearer, email, password = _require_auth_inputs(
        AuthPayload(email=payload.email, password=payload.password), authorization
    )
    try:
        _, uid, _, _ = authenticate_user(
            bearer_token=bearer, email=email, password=password
        )
    except Exception as exc:
        raise HTTPException(status_code=401, detail=str(exc)) from exc
    _, model = _load_artifacts(uid)
    if model is None:
        raise HTTPException(
            status_code=400,
            detail="Model not trained yet. Click 'Sync & Train on Real Data' first.",
        )
    now = datetime.now()
    # Adjust weekday to match is_weekend flag for feature building
    target_weekday = 5 if payload.is_weekend else 2
    days_diff = target_weekday - now.weekday()
    dt = now.replace(hour=max(0, min(23, payload.hour))) + timedelta(days=days_diff)
    iso = dt.isoformat()

    feat = build_feature_text(
        payee=payload.payee,
        amount_paise=int(round(payload.amount_inr * 100)),
        timestamp_iso=iso,
        upi_vpa=payload.upi_vpa,
    )
    pred = str(model.predict([feat])[0])
    probs = model.predict_proba([feat])[0]
    classes = list(model.classes_)
    breakdown = {
        str(c): round(float(p) * 100, 1) for c, p in zip(classes, probs)
    }
    return {
        "predicted_bucket": pred,
        "confidence_pct": round(float(max(probs)) * 100, 1),
        "probabilities": breakdown,
    }


@app.post("/api/forecast/goal")
def api_forecast_goal(payload: GoalPayload) -> dict[str, Any]:
    res = forecast_goal(
        item_name=payload.item_name,
        target_price=payload.target_price,
        already_saved=payload.already_saved,
        monthly_saving=payload.monthly_saving,
        annual_return_pct=payload.annual_return_pct,
        annual_inflation_pct=payload.annual_inflation_pct,
        extra_daily_cut=payload.extra_daily_cut,
    )
    return {
        **res.__dict__,
        "disclaimer": "End-of-month compounding math with ceil rounding. Illustrative only.",
    }


@app.post("/api/forecast/wealth")
def api_forecast_wealth(payload: WealthPayload) -> dict[str, Any]:
    wealth = forecast_wealth_comparison(
        monthly_saving=payload.monthly_saving,
        years=payload.years,
        initial_amount=payload.initial_amount,
        custom_sip_pct=payload.custom_sip_pct,
    )
    live = fetch_live_benchmarks(available_rupees=payload.available_for_units)
    return {"wealth": wealth, "live_benchmarks": live}


_KNOWN_FEATURES = [
    "home",
    "spends",
    "regulars",
    "settings",
    "add_manual",
    "tag_sheet",
    "merge_txn",
    "group_split",
]


@app.post("/api/monitor")
def api_monitor(
    payload: AuthPayload | None = None,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    """Strictly read-only health, feature-usage & balance audit endpoint."""
    bearer, email, password = _require_auth_inputs(payload, authorization)
    try:
        snap = fetch_real_user_snapshot(
            email=email, password=password, bearer_token=bearer
        )
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    # 1. Background & parser health (hint only)
    health = snap.capture_health or {}
    parsed_count = int(health.get("parsed_count") or 0)
    unreadable_count = int(health.get("unreadable_count") or 0)
    total_auto = parsed_count + unreadable_count
    parse_success_pct = (
        round((parsed_count / total_auto) * 100.0, 1) if total_auto > 0 else None
    )

    # 2. Feature usage across last 7 / 14 / 30 local IST days
    ist_today = (datetime.now(timezone.utc) + timedelta(hours=5, minutes=30)).date()
    cutoff_7 = (ist_today - timedelta(days=6)).isoformat()
    cutoff_14 = (ist_today - timedelta(days=13)).isoformat()
    cutoff_30 = (ist_today - timedelta(days=29)).isoformat()

    usage_7: dict[str, int] = {}
    usage_14: dict[str, int] = {}
    usage_30: dict[str, int] = {}
    for row in snap.feature_usage_daily:
        d = str(row.get("local_date") or "")
        fn = str(row.get("feature_name") or "")
        c = int(row.get("tap_count") or 0)
        if not fn or c <= 0:
            continue
        if d >= cutoff_30:
            usage_30[fn] = usage_30.get(fn, 0) + c
        if d >= cutoff_14:
            usage_14[fn] = usage_14.get(fn, 0) + c
        if d >= cutoff_7:
            usage_7[fn] = usage_7.get(fn, 0) + c

    all_features = sorted(set(_KNOWN_FEATURES) | set(usage_30.keys()))
    feature_rows = [
        {
            "feature": fn,
            "taps_7d": usage_7.get(fn, 0),
            "taps_14d": usage_14.get(fn, 0),
            "taps_30d": usage_30.get(fn, 0),
            "unused_14d": usage_14.get(fn, 0) == 0,
        }
        for fn in all_features
    ]

    # 3. Data-based feature activity (free signal from existing tables)
    src_counts: dict[str, int] = {}
    untagged_debits = 0
    for t in snap.transactions:
        src = str(t.get("source") or "unknown")
        src_counts[src] = src_counts.get(src, 0) + 1
        if t.get("type") == "debit" and not t.get("bucket"):
            untagged_debits += 1

    # Possible duplicate scan (same amount + payee within 5 mins)
    possible_dups: list[dict[str, Any]] = []
    sorted_txns = sorted(
        snap.transactions, key=lambda x: str(x.get("timestamp") or ""), reverse=True
    )
    for i in range(len(sorted_txns) - 1):
        a, b = sorted_txns[i], sorted_txns[i + 1]
        if a.get("amount_paise") == b.get("amount_paise") and (
            (a.get("payee") or "").strip().lower()
            == (b.get("payee") or "").strip().lower()
        ):
            try:
                ta = datetime.fromisoformat(str(a["timestamp"]).replace("Z", "+00:00"))
                tb = datetime.fromisoformat(str(b["timestamp"]).replace("Z", "+00:00"))
                if abs((ta - tb).total_seconds()) <= 300:
                    possible_dups.append(
                        {
                            "payee": a.get("payee"),
                            "amount_inr": round(int(a.get("amount_paise", 0)) / 100.0, 2),
                            "timestamp": a.get("timestamp"),
                        }
                    )
            except Exception:
                pass

    accounts_summary = [
        {
            "name": a.get("name"),
            "is_cash": bool(a.get("is_cash")),
            "balance_inr": round(int(a.get("balance_paise", 0)) / 100.0, 2),
        }
        for a in snap.accounts
    ]

    return {
        "read_only": True,
        "last_synced_at": health.get("last_synced_at"),
        "capture_health": {
            "sms_permission_granted": health.get("sms_permission_granted"),
            "notif_listener_enabled": health.get("notif_listener_enabled"),
            "last_listener_bound_at": health.get("last_listener_bound_at"),
            "last_sms_parsed_at": health.get("last_sms_parsed_at"),
            "last_upi_parsed_at": health.get("last_upi_parsed_at"),
            "parsed_count": parsed_count,
            "unreadable_count": unreadable_count,
            "parse_success_pct": parse_success_pct,
            "hint_note": "Hint only: missing heartbeat can mean killed listener, offline phone, or zero transactions.",
        },
        "feature_usage": feature_rows,
        "data_activity": {
            "transactions_by_source": src_counts,
            "payee_rules_count": len(snap.payee_rules),
            "recurring_bills_count": len(snap.recurring_bills),
            "friend_loans_count": len(snap.friend_loans),
        },
        "audit": {
            "accounts": accounts_summary,
            "untagged_debits": untagged_debits,
            "possible_duplicates": possible_dups[:10],
            "stale_note": "Cloud snapshot only. Check last_synced_at before treating any difference as drift; edit only on phone.",
        },
    }


@app.get("/", response_class=HTMLResponse)
def index() -> str:
    has_env_creds = bool(os.getenv("SUPABASE_EMAIL") and os.getenv("SUPABASE_PASSWORD"))
    return _HTML_TEMPLATE.replace(
        "__HAS_ENV_CREDS__", "true" if has_env_creds else "false"
    )


_HTML_TEMPLATE = """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Kanakkan CFO — Model & Forecaster Lab</title>
  <link rel="preconnect" href="https://fonts.googleapis.com">
  <link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600&family=Plus+Jakarta+Sans:wght@700;800&display=swap" rel="stylesheet">
  <style>
    :root {
      --bg: #0F1413; --card: #171E1C; --teal: #0F766E; --mint: #CCFBF1;
      --text: #F6F8F7; --muted: #9CA3AF; --border: rgba(255,255,255,0.09);
    }
    * { box-sizing: border-box; }
    body { margin: 0; font-family: 'Inter', sans-serif; background: var(--bg); color: var(--text); padding: 16px; }
    .wrap { max-width: 820px; margin: 0 auto; }
    h1, h2, h3 { font-family: 'Plus Jakarta Sans', sans-serif; margin: 0 0 8px; }
    .header { display: flex; align-items: center; gap: 12px; margin-bottom: 18px; }
    .logo { width: 42px; height: 42px; border-radius: 12px; background: var(--teal); display: grid; place-items: center; font-weight: 800; font-size: 20px; }
    .card { background: var(--card); border: 1px solid var(--border); border-radius: 16px; padding: 16px; margin-bottom: 14px; }
    .row { display: flex; gap: 10px; flex-wrap: wrap; }
    .col { flex: 1; min-width: 160px; }
    label { display: block; font-size: 12px; color: var(--muted); margin-bottom: 4px; }
    input, select { width: 100%; padding: 10px 12px; border-radius: 10px; border: 1px solid var(--border); background: #0B100F; color: var(--text); font-size: 14px; }
    button { background: var(--teal); color: #fff; border: none; padding: 11px 16px; border-radius: 10px; font-weight: 600; cursor: pointer; font-size: 14px; }
    button.secondary { background: #232D2A; }
    .tabs { display: flex; gap: 8px; margin-bottom: 14px; }
    .tab { flex: 1; text-align: center; padding: 10px; border-radius: 10px; background: var(--card); border: 1px solid var(--border); cursor: pointer; font-weight: 600; }
    .tab.active { background: var(--teal); border-color: var(--teal); }
    table { width: 100%; border-collapse: collapse; font-size: 13px; margin-top: 10px; }
    th, td { text-align: left; padding: 8px 6px; border-bottom: 1px solid var(--border); }
    .pill { display: inline-block; padding: 3px 9px; border-radius: 20px; font-size: 12px; font-weight: 700; background: rgba(15,118,110,0.25); color: var(--mint); }
    .muted { color: var(--muted); font-size: 12px; }
    .hidden { display: none; }
    .ok { color: #4ADE80; font-weight: 700; }
    .bad { color: #F87171; font-weight: 700; }
  </style>
</head>
<body>
<div class="wrap">
  <div class="header">
    <div class="logo">K</div>
    <div>
      <h2>Kanakkan CFO Lab</h2>
      <div class="muted">100% Real Supabase Data • ML Classifier + Goal & Wealth Forecaster</div>
    </div>
  </div>

  <div class="card">
    <div class="row" style="align-items:flex-end;">
      <div class="col">
        <label>Supabase Email</label>
        <input id="email" type="email" placeholder="your@email.com" />
      </div>
      <div class="col">
        <label>Password</label>
        <input id="password" type="password" placeholder="••••••" />
      </div>
      <div>
        <button onclick="syncAndTrain()">Sync & Train Real Data</button>
      </div>
    </div>
    <div id="syncStatus" class="muted" style="margin-top:8px;"></div>
  </div>

  <div class="tabs">
    <div id="tabBtn1" class="tab active" onclick="switchTab(1)">ML Scorecard & Test</div>
    <div id="tabBtn2" class="tab" onclick="switchTab(2)">CFO: Buy a Goal ⇄ Grow Wealth</div>
    <div id="tabBtn3" class="tab" onclick="switchTab(3)">Monitor & Audit (Read-Only)</div>
  </div>

  <div id="tab1">
    <div class="card">
      <h3>Verification Scorecard (Actual vs Predicted)</h3>
      <div id="scoreSummary" class="muted">Click "Sync & Train Real Data" to evaluate on your real Supabase transactions.</div>
      <div style="overflow-x:auto;">
        <table id="scoreTable" class="hidden">
          <thead><tr><th>Payee</th><th>Amount</th><th>Actual</th><th>Predicted</th><th>Conf</th><th>Match</th></tr></thead>
          <tbody></tbody>
        </table>
      </div>
    </div>

    <div class="card">
      <h3>Test New Spend Prediction</h3>
      <div class="row" style="align-items:flex-end;">
        <div class="col"><label>Payee</label><input id="pPayee" placeholder="e.g. Kailash Cafe" /></div>
        <div class="col"><label>Amount (₹)</label><input id="pAmt" type="number" value="104" /></div>
        <div class="col"><label>Hour (0-23)</label><input id="pHour" type="number" value="16" /></div>
        <div><button class="secondary" onclick="testPredict()">Predict</button></div>
      </div>
      <div id="predResult" style="margin-top:10px;"></div>
    </div>
  </div>

  <div id="tab2" class="hidden">
    <div class="tabs">
      <div id="modeBtn1" class="tab active" onclick="switchCfoMode(1)">Mode 1: Buy a Goal</div>
      <div id="modeBtn2" class="tab" onclick="switchCfoMode(2)">Mode 2: Grow Wealth</div>
    </div>

    <div id="cfoGoal" class="card">
      <h3>Buy a Goal (Bike / Laptop / Phone)</h3>
      <div class="row">
        <div class="col"><label>Item Name</label><input id="gItem" value="Bike" /></div>
        <div class="col"><label>Target Price (₹)</label><input id="gPrice" type="number" value="150000" /></div>
        <div class="col"><label>Already Saved for Goal (₹)</label><input id="gSaved" type="number" value="0" /></div>
      </div>
      <div class="row" style="margin-top:10px;">
        <div class="col"><label>Monthly Saving (₹)</label><input id="gMonthly" type="number" value="5000" /></div>
        <div class="col"><label>RD Return % (Assumed)</label><input id="gRet" type="number" value="7" step="0.5" /></div>
        <div class="col"><label>Price Inflation %</label><input id="gInf" type="number" value="0" step="0.5" /></div>
        <div class="col"><label>Extra Daily Want Cut (₹)</label><input id="gCut" type="number" value="50" /></div>
      </div>
      <div style="margin-top:12px;"><button onclick="runGoal()">Calculate Goal Timeline</button></div>
      <div id="goalOut" style="margin-top:12px;"></div>
    </div>

    <div id="cfoWealth" class="card hidden">
      <h3>Grow Wealth (Assumed Benchmark Comparison)</h3>
      <div class="row">
        <div class="col"><label>Monthly Saving (₹)</label><input id="wMonthly" type="number" value="5000" /></div>
        <div class="col"><label>Years</label><input id="wYears" type="number" value="5" /></div>
        <div class="col"><label>SIP Assumed Return %</label><input id="wSip" type="number" value="12" step="0.5" /></div>
        <div class="col"><label>Lump Sum / Available (₹)</label><input id="wAvail" type="number" value="10000" /></div>
      </div>
      <div style="margin-top:12px;"><button onclick="runWealth()">Compare Wealth + Live ETF Rates</button></div>
      <div id="wealthOut" style="margin-top:12px;"></div>
    </div>
  </div>

  <div id="tab3" class="hidden">
    <div class="card">
      <div class="row" style="justify-content:space-between; align-items:center;">
        <div>
          <h3>Capture & Sync Health (Read-Only)</h3>
          <div id="monSyncMeta" class="muted">Click "Sync & Train Real Data" or Refresh to inspect cloud state.</div>
        </div>
        <button class="secondary" onclick="loadMonitor()">Refresh Monitor</button>
      </div>
      <div id="monHealth" style="margin-top:10px;"></div>
    </div>
    <div class="card">
      <h3>Feature Usage (Local IST Days: Used vs Unused)</h3>
      <div id="monUsage" class="muted">No data loaded yet.</div>
    </div>
    <div class="card">
      <h3>Cloud Balance & Data Audit (Read-Only)</h3>
      <div id="monAudit" class="muted">No data loaded yet.</div>
    </div>
  </div>
</div>

<script>
  const hasEnv = __HAS_ENV_CREDS__;
  function creds() {
    const email = document.getElementById('email').value.trim();
    const password = document.getElementById('password').value;
    return (email && password) ? { email, password } : {};
  }
  function switchTab(n) {
    document.getElementById('tab1').classList.toggle('hidden', n !== 1);
    document.getElementById('tab2').classList.toggle('hidden', n !== 2);
    document.getElementById('tab3').classList.toggle('hidden', n !== 3);
    document.getElementById('tabBtn1').classList.toggle('active', n === 1);
    document.getElementById('tabBtn2').classList.toggle('active', n === 2);
    document.getElementById('tabBtn3').classList.toggle('active', n === 3);
  }
  function switchCfoMode(n) {
    document.getElementById('cfoGoal').classList.toggle('hidden', n !== 1);
    document.getElementById('cfoWealth').classList.toggle('hidden', n !== 2);
    document.getElementById('modeBtn1').classList.toggle('active', n === 1);
    document.getElementById('modeBtn2').classList.toggle('active', n === 2);
  }
  // Only interpolate text or quoted class names. Keep all markup static.
  function markup(parts, ...values) {
    const entities = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
    return values.reduce((html, value, i) =>
      html + String(value).replace(/[&<>"']/g, c => entities[c]) + parts[i + 1], parts[0]);
  }
  function renderScorecard(d) {
    const sum = document.getElementById('scoreSummary');
    const tbl = document.getElementById('scoreTable');
    const tbody = tbl.querySelector('tbody');
    tbody.replaceChildren();
    if (d.status !== 'trained') {
      sum.textContent = d.message || 'Not trained yet.';
      tbl.classList.add('hidden');
      return;
    }
    const f1 = d.macro_f1_pct != null ? ` • Macro F1: ${d.macro_f1_pct}%` : '';
    sum.innerHTML = markup`<span class="pill">Accuracy: ${d.accuracy_pct}% (${d.matched_count}/${d.tested_count})${f1}</span> &nbsp; ${d.evaluation_method} • Real tagged debits: ${d.tagged_debits_count}`;
    tbl.classList.remove('hidden');
    for (const r of d.rows) {
      const row = tbody.insertRow();
      for (const value of [r.payee, '₹' + r.amount_inr, r.actual, r.predicted, r.confidence_pct + '%']) {
        row.insertCell().textContent = value;
      }
      const result = row.insertCell();
      result.className = r.match ? 'ok' : 'bad';
      result.textContent = r.match ? '✓' : '✗';
    }
  }
  // Keep both tokens in memory. Share a single rotation across parallel requests.
  let session = null, pendingAuth = null;
  async function ensureAuth(force = false) {
    if (pendingAuth) return pendingAuth;
    if (session && !force && Date.now() < session.until) return session;
    pendingAuth = (async () => {
      const previous = session;
      const body = previous ? {refresh_token:previous.refresh_token} : creds();
      if (!previous && !body.email && !hasEnv) throw new Error('Enter Supabase email and password.');
      const res = await fetch(previous ? '/api/auth/refresh' : '/api/auth/login', {
        method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify(body)
      });
      if (!res.ok) {
        if (res.status === 401) session = null;
        throw new Error(previous ? 'Refresh failed. Sign in again.' : 'Sign-in failed.');
      }
      const data = await res.json();
      if (!data.access_token || !data.refresh_token || (previous && previous.user_id !== data.user_id)) {
        session = null;
        throw new Error('Invalid session. Sign in again.');
      }
      document.getElementById('password').value = '';
      session = {...data, until: Date.now() + Math.max(0, (data.expires_in || 3600)-60)*1000};
      return session;
    })();
    try { return await pendingAuth; } finally { pendingAuth = null; }
  }
  async function authFetch(url, options) {
    const send = s => fetch(url, {...options, headers:{
      'Content-Type':'application/json', Authorization:'Bearer ' + s.access_token
    }});
    const initial = await ensureAuth();
    const response = await send(initial);
    if (response.status !== 401 || !session || session.user_id !== initial.user_id) return response;
    try {
      const next = session === initial ? await ensureAuth(true) : session;
      if (next.user_id !== initial.user_id) return response;
      const retry = await send(next);
      if (retry.status === 401 && session === next) session = null;
      return retry;
    } catch (_) { return response; }
  }
  async function syncAndTrain() {
    const st = document.getElementById('syncStatus');
    st.textContent = 'Signing in & training on real Supabase data...';
    try {
      if (pendingAuth) await pendingAuth;
      if (creds().email || (session && document.getElementById('email').value.trim().toLowerCase() !== session.email && !hasEnv)) session = null;
      await ensureAuth();
      const [trRes, snRes] = await Promise.all([
        authFetch('/api/train', { method:'POST', body: JSON.stringify({}) }),
        authFetch('/api/snapshot', { method:'POST', body: JSON.stringify({}) })
      ]);
      const tr = await trRes.json();
      const sn = await snRes.json();
      if (!trRes.ok) throw new Error(tr.detail || 'Train failed');
      renderScorecard(tr);
      if (snRes.ok) {
        st.textContent = `Synced ${sn.email}: ${sn.transactions_count} transactions • Total Balance ₹${sn.total_balance_inr} • Savings Goal ₹${sn.savings_goal_inr}`;
        if (sn.savings_goal_inr > 0) {
          document.getElementById('gMonthly').value = sn.savings_goal_inr;
          document.getElementById('wMonthly').value = sn.savings_goal_inr;
        }
        if (sn.allocated_saving_inr > 0) document.getElementById('gSaved').value = sn.allocated_saving_inr;
        if (sn.total_balance_inr > 0) document.getElementById('wAvail').value = sn.total_balance_inr;
      }
      loadMonitor();
    } catch (e) {
      st.textContent = 'Error: ' + e.message;
    }
  }
  async function testPredict() {
    const out = document.getElementById('predResult');
    try { await ensureAuth(); } catch (e) { out.innerHTML = markup`<span class="bad">${e.message}</span>`; return; }
    const res = await authFetch('/api/predict', {
      method:'POST',
      body: JSON.stringify({
        payee: document.getElementById('pPayee').value,
        amount_inr: Number(document.getElementById('pAmt').value || 0),
        hour: Number(document.getElementById('pHour').value || 12)
      })
    });
    const d = await res.json();
    if (!res.ok) { out.innerHTML = markup`<span class="bad">${d.detail}</span>`; return; }
    out.innerHTML = markup`<span class="pill">Predicted: ${d.predicted_bucket.toUpperCase()} (${d.confidence_pct}%)</span>`;
  }
  async function runGoal() {
    const res = await fetch('/api/forecast/goal', {
      method:'POST', headers:{'Content-Type':'application/json'},
      body: JSON.stringify({
        item_name: document.getElementById('gItem').value,
        target_price: Number(document.getElementById('gPrice').value),
        already_saved: Number(document.getElementById('gSaved').value),
        monthly_saving: Number(document.getElementById('gMonthly').value),
        annual_return_pct: Number(document.getElementById('gRet').value),
        annual_inflation_pct: Number(document.getElementById('gInf').value),
        extra_daily_cut: Number(document.getElementById('gCut').value)
      })
    });
    const d = await res.json();
    document.getElementById('goalOut').innerHTML = markup`
      <div><b>${d.item_name}</b> • Progress: <b>${d.progress_pct}%</b></div>
      <div>Plain Saving: <b>${d.months_plain ?? '∞'} months</b> • With ${d.annual_return_pct}% RD: <b>${d.months_with_return ?? '∞'} months</b></div>
      <div>With ₹${document.getElementById('gCut').value}/day cut (₹${d.boost_monthly_saving}/mo): <b>${d.months_with_boost ?? '∞'} months</b> (${d.months_saved_by_boost ?? 0} months faster!)</div>
      <div class="muted" style="margin-top:6px;">${d.disclaimer}</div>`;
  }
  async function runWealth() {
    const res = await fetch('/api/forecast/wealth', {
      method:'POST', headers:{'Content-Type':'application/json'},
      body: JSON.stringify({
        monthly_saving: Number(document.getElementById('wMonthly').value),
        years: Number(document.getElementById('wYears').value),
        custom_sip_pct: Number(document.getElementById('wSip').value),
        available_for_units: Number(document.getElementById('wAvail').value)
      })
    });
    const d = await res.json();
    let html = markup`<table><thead><tr><th>Benchmark</th><th>Rate</th><th>Projected</th><th>Low–High Range</th></tr></thead><tbody>`;
    for (const b of d.wealth.benchmarks) {
      html += markup`<tr><td>${b.name}</td><td>${b.rate_pct}%</td><td><b>₹${b.projected_value.toLocaleString('en-IN')}</b></td><td class="muted">₹${b.low_estimate.toLocaleString('en-IN')} – ₹${b.high_estimate.toLocaleString('en-IN')}</td></tr>`;
    }
    html += markup`</tbody></table><div class="muted" style="margin-top:6px;">${d.wealth.disclaimer}</div>`;
    if (d.live_benchmarks.quotes.length) {
      html += markup`<div style="margin-top:12px;"><b>Live Indicative Market Units for ₹${d.live_benchmarks.available_inr}:</b></div>`;
      for (const q of d.live_benchmarks.quotes) {
        html += markup`<div class="muted">• ${q.label} (${q.symbol}): ₹${q.price_inr} → ~<b>${q.indicative_units} units</b></div>`;
      }
      html += markup`<div class="muted">${d.live_benchmarks.disclaimer}</div>`;
    }
    document.getElementById('wealthOut').innerHTML = html;
  }
  function fmtTs(ts) {
    if (!ts) return 'Never / Not synced yet';
    try { return new Date(ts).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata' }) + ' IST'; }
    catch (_) { return ts; }
  }
  async function loadMonitor() {
    try { await ensureAuth(); } catch (e) {
      document.getElementById('monSyncMeta').innerHTML = markup`<span class="bad">${e.message}</span>`;
      return;
    }
    const res = await authFetch('/api/monitor', {
      method: 'POST', body: JSON.stringify({})
    });
    const d = await res.json();
    if (!res.ok) {
      document.getElementById('monSyncMeta').innerHTML = markup`<span class="bad">${d.detail || 'Monitor error'}</span>`;
      return;
    }
    document.getElementById('monSyncMeta').innerHTML = markup`Last synced from phone: <b>${fmtTs(d.last_synced_at)}</b> • <span class="muted">${d.audit.stale_note}</span>`;
    const h = d.capture_health;
    document.getElementById('monHealth').innerHTML = markup`
      <div class="row">
        <div class="col"><span class="pill">SMS Perm: ${h.sms_permission_granted ? 'ON' : 'OFF/Unknown'}</span></div>
        <div class="col"><span class="pill">Notif Listener: ${h.notif_listener_enabled ? 'ON' : 'OFF/Unknown'}</span></div>
        <div class="col"><span class="pill">Parser Success: ${h.parse_success_pct !== null ? h.parse_success_pct + '%' : 'N/A'} (${h.parsed_count}/${h.parsed_count + h.unreadable_count})</span></div>
      </div>
      <div class="muted" style="margin-top:8px;">Listener bound: ${fmtTs(h.last_listener_bound_at)} • Last SMS parsed: ${fmtTs(h.last_sms_parsed_at)} • Last UPI notif: ${fmtTs(h.last_upi_parsed_at)}</div>
      <div class="muted" style="margin-top:4px;">${h.hint_note}</div>`;

    let uHtml = markup`<table><thead><tr><th>Feature</th><th>7 Days</th><th>14 Days</th><th>30 Days</th><th>Status</th></tr></thead><tbody>`;
    for (const f of d.feature_usage) {
      uHtml += markup`<tr><td>${f.feature}</td><td>${f.taps_7d}</td><td>${f.taps_14d}</td><td>${f.taps_30d}</td><td class="${f.unused_14d ? 'bad' : 'ok'}">${f.unused_14d ? 'Unused 14d' : 'Active'}</td></tr>`;
    }
    uHtml += markup`</tbody></table>`;
    const da = d.data_activity;
    uHtml += markup`<div class="muted" style="margin-top:8px;">Data activity → Sources: ${JSON.stringify(da.transactions_by_source)} • Rules: ${da.payee_rules_count} • Bills: ${da.recurring_bills_count} • Friend Loans: ${da.friend_loans_count}</div>`;
    document.getElementById('monUsage').innerHTML = uHtml;

    const au = d.audit;
    let aHtml = markup`<table><thead><tr><th>Account</th><th>Type</th><th>Cloud Balance</th></tr></thead><tbody>`;
    for (const a of au.accounts) {
      aHtml += markup`<tr><td>${a.name}</td><td>${a.is_cash ? 'Cash' : 'Bank'}</td><td><b>₹${a.balance_inr.toLocaleString('en-IN')}</b></td></tr>`;
    }
    aHtml += markup`</tbody></table>`;
    aHtml += markup`<div style="margin-top:8px;">Untagged debits: <b>${au.untagged_debits}</b> • Possible duplicates (≤5m): <b>${au.possible_duplicates.length}</b></div>`;
    for (const dup of au.possible_duplicates) {
      aHtml += markup`<div class="muted">• ${dup.payee} ₹${dup.amount_inr} (${fmtTs(dup.timestamp)})</div>`;
    }
    document.getElementById('monAudit').innerHTML = aHtml;
  }
</script>
</body>
</html>"""
