"""Kanakkan CFO - Standalone ML Classifier & Goal/Wealth Forecaster Server."""

from __future__ import annotations

from uuid import UUID
import math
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
from pydantic import BaseModel, Field, field_validator

from cfo_engine import (
    fetch_live_benchmarks,
    forecast_goal,
    forecast_wealth_comparison,
)
from supabase_loader import authenticate_user, fetch_real_user_snapshot
from train import _is_balance_adjustment, _is_own_transfer, build_feature_text, ensure_model, train_and_verify

app = FastAPI(title="Kanakkan CFO", version="1.0.0")
MAX_REQUEST_BYTES = 65536


@app.middleware("http")
async def _limit_body_size(request: Request, call_next):
    content_length = request.headers.get("content-length")
    if content_length and content_length.isdigit() and int(content_length) > MAX_REQUEST_BYTES:
        return JSONResponse(status_code=413, content={"detail": "Request payload too large."})
    return await call_next(request)


class AuthPayload(BaseModel):
    email: str | None = None
    password: str | None = None


class PredictPayload(BaseModel):
    payee: str = Field(..., min_length=1, max_length=120)
    amount_inr: float = Field(..., gt=0, allow_inf_nan=False)
    hour: int = Field(default=12, ge=0, le=23)
    is_weekend: bool = False
    upi_vpa: str | None = Field(default=None, max_length=160)
    email: str | None = None
    password: str | None = None

    @field_validator("payee")
    @classmethod
    def _validate_payee(cls, value: str) -> str:
        cleaned = value.strip()
        if not cleaned:
            raise ValueError("Please enter a payee name.")
        if len(cleaned) > 120:
            raise ValueError("Payee name must be 120 characters or fewer.")
        return cleaned

    @field_validator("amount_inr")
    @classmethod
    def _validate_amount(cls, value: float) -> float:
        if not math.isfinite(value) or value <= 0:
            raise ValueError("Please enter an amount greater than zero.")
        return value


class GoalPayload(BaseModel):
    item_name: str = "Bike"
    target_price: float = 150000
    already_saved: float = 0
    monthly_saving: float = 5000
    annual_return_pct: float = 7.0
    annual_inflation_pct: float = 0.0
    extra_daily_cut: float = 50.0


class WealthPayload(BaseModel):
    monthly_saving: float = Field(default=5000, ge=0)
    years: int = Field(default=5, ge=1, le=50)
    initial_amount: float = Field(default=0, ge=0)
    custom_sip_pct: float = Field(default=12.0, ge=0, le=100)
    available_for_units: float = Field(default=10000.0, ge=0)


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


@app.delete("/api/account/artifacts")
def delete_account_artifacts(
    authorization: str | None = Header(default=None),
) -> dict[str, str]:
    bearer = _extract_bearer(authorization)
    if not bearer:
        raise HTTPException(status_code=401, detail="Authorization Bearer JWT required.")
    snapshot = fetch_real_user_snapshot(bearer_token=bearer)
    _check_rate_limit("delete_artifacts", snapshot.user_id, max_calls=5)
    model_store.delete_user_artifacts(snapshot.user_id)
    return {"status": "deleted"}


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


@app.post("/api/model/ensure")
def api_ensure_model(
    request: Request,
    payload: AuthPayload | None = None,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    _check_rate_limit("ensure", request.client.host if request.client else "anon", 30)
    bearer, email, password = _require_auth_inputs(payload, authorization)
    try:
        return ensure_model(email=email, password=password, bearer_token=bearer)
    except model_store.StorageError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@app.post("/api/train")
def api_train(
    request: Request,
    payload: AuthPayload | None = None,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    _check_rate_limit("train", request.client.host if request.client else "anon", 10)
    bearer, email, password = _require_auth_inputs(payload, authorization)
    try:
        return train_and_verify(
            email=email, password=password, bearer_token=bearer, force=True
        )
    except model_store.StorageError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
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
        visible_txns = [t for t in snap.transactions if not _is_balance_adjustment(t) and not _is_own_transfer(t)]
        saving_txns_inr = round(
            sum(
                int(t.get("amount_paise", 0))
                for t in visible_txns
                if t.get("type") == "debit" and t.get("bucket") == "saving"
            )
            / 100.0,
            2,
        )
        cash_inr = round(
            sum(int(a.get("balance_paise", 0)) for a in snap.accounts if a.get("is_cash")) / 100.0, 2
        )
        bank_inr = round(total_balance_inr - cash_inr, 2)
        bucket_totals = {"need": 0.0, "want": 0.0, "saving": 0.0}
        for t in visible_txns:
            if t.get("type") == "debit":
                b = str(t.get("bucket") or "")
                if b in bucket_totals:
                    bucket_totals[b] = round(
                        bucket_totals[b] + int(t.get("amount_paise", 0)) / 100.0, 2
                    )
        recent_txns = [
            {
                "payee": t.get("payee") or "Unknown",
                "amount_inr": round(int(t.get("amount_paise", 0)) / 100.0, 2),
                "type": t.get("type") or "debit",
                "bucket": t.get("bucket") or "",
                "source": t.get("source") or "manual",
                "timestamp": t.get("timestamp") or "",
            }
            for t in visible_txns[:10]
        ]
        return {
            "email": snap.email,
            "accounts_count": len(snap.accounts),
            "transactions_count": len(visible_txns),
            "total_balance_inr": total_balance_inr,
            "cash_balance_inr": cash_inr,
            "bank_balance_inr": bank_inr,
            "salary_inr": salary_inr,
            "savings_goal_inr": goal_inr,
            "allocated_saving_inr": saving_txns_inr,
            "bucket_totals_inr": bucket_totals,
            "accounts": [
                {
                    "name": a.get("name"),
                    "is_cash": bool(a.get("is_cash")),
                    "balance_inr": round(int(a.get("balance_paise", 0)) / 100.0, 2),
                }
                for a in snap.accounts
            ],
            "recent_transactions": recent_txns,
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


def _diagnostic_owner(authorization: str | None):
    token = _extract_bearer(authorization)
    if not token:
        raise HTTPException(401, "Sign in again.")
    try:
        client, uid, _, _ = authenticate_user(bearer_token=token)
        return client, uid
    except PermissionError as exc:
        raise HTTPException(401, "Sign in again.") from exc
    except Exception as exc:
        raise HTTPException(503, "Authentication unavailable.") from exc


@app.get("/api/diagnostics")
def diagnostic_history(authorization: str | None = Header(default=None)):
    client, uid = _diagnostic_owner(authorization)
    try:
        result = (client.table("app_error_events")
                  .select("id,occurred_at,screen,operation,error_class,frames,actions,build,lifecycle,resolved")
                  .eq("user_id", uid).order("occurred_at", desc=True).limit(100).execute())
        return JSONResponse(result.data, headers={"Cache-Control": "no-store"})
    except Exception as exc:
        raise HTTPException(503, "Error history unavailable.") from exc


class DiagnosticStatus(BaseModel):
    resolved: bool


@app.patch("/api/diagnostics/{event_id}")
def diagnostic_status(event_id: UUID, payload: DiagnosticStatus,
                      authorization: str | None = Header(default=None)):
    client, uid = _diagnostic_owner(authorization)
    try:
        result = (client.table("app_error_events").update({"resolved": payload.resolved})
                  .eq("user_id", uid).eq("id", str(event_id)).execute())
    except Exception as exc:
        raise HTTPException(503, "Could not update status.") from exc
    if not result.data:
        raise HTTPException(404, "Event unavailable.")
    return {"resolved": payload.resolved}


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
    non_adj_txns = [t for t in snap.transactions if not _is_balance_adjustment(t) and not _is_own_transfer(t)]
    for t in non_adj_txns:
        src = str(t.get("source") or "unknown")
        src_counts[src] = src_counts.get(src, 0) + 1
        if t.get("type") == "debit" and not t.get("bucket"):
            untagged_debits += 1

    # Possible duplicate scan (same amount + payee within 5 mins)
    possible_dups: list[dict[str, Any]] = []
    sorted_txns = sorted(
        non_adj_txns, key=lambda x: str(x.get("timestamp") or ""), reverse=True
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
  <link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=Plus+Jakarta+Sans:wght@700;800&display=swap" rel="stylesheet">
  <style>
    :root {
      --canvas: #EEF3F2;
      --surface: #FFFFFF;
      --teal: #0F766E;
      --teal-deep: #0B4F4A;
      --teal-dark: #083B37;
      --ink: #0F1413;
      --muted: #64748B;
      --gold: #D49B35;
      --gold-hover: #BF8826;
      --mint: #CCFBF1;
      --border: #E2E8F0;
      --ok: #15803D;
      --bad: #B91C1C;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0; font-family: 'Inter', sans-serif;
      background: var(--canvas);
      color: var(--ink); min-height: 100vh; padding: 0;
    }
    h1, h2, h3, h4 { font-family: 'Plus Jakarta Sans', sans-serif; margin: 0; }
    .shell {
      width: 100%; margin: 0; background: var(--canvas);
      border-radius: 0; display: flex; height: 100vh;
      overflow: hidden;
    }
    .sidebar {
      width: 240px; flex-shrink: 0;
      background: linear-gradient(180deg, var(--teal-deep) 0%, var(--teal-dark) 100%);
      color: #fff; padding: 26px 0 22px 18px;
      display: flex; flex-direction: column; justify-content: space-between;
    }
    .brand { display: flex; align-items: center; gap: 11px; padding-right: 18px; margin-bottom: 20px; }
    .logo {
      width: 42px; height: 42px; border-radius: 13px; background: var(--ink);
      color: #fff; display: grid; place-items: center; font-weight: 800; font-size: 20px;
      font-family: 'Plus Jakarta Sans', sans-serif;
      box-shadow: 0 6px 16px rgba(0,0,0,0.28);
    }
    .user-box {
      padding: 12px 14px; margin-right: 18px; margin-bottom: 18px;
      background: rgba(255,255,255,0.08); border-radius: 14px;
    }
    .user-email { font-size: 12px; font-weight: 600; color: #E2F4F1; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .user-bal { font-size: 18px; font-weight: 800; font-family: 'Plus Jakarta Sans', sans-serif; margin-top: 4px; color: #fff; }
    .nav { position: relative; display: flex; flex-direction: column; gap: 6px; }
    .nav-indicator {
      position: absolute; left: 0; right: 0; top: 0; height: 43px;
      background: var(--canvas); border-radius: 26px 0 0 26px;
      transition: transform 0.28s cubic-bezier(0.22, 1, 0.36, 1);
      pointer-events: none; z-index: 0;
    }
    .nav-indicator::before,
    .nav-indicator::after {
      content: ""; position: absolute; right: 0; width: 22px; height: 22px;
      pointer-events: none; background: transparent;
    }
    .nav-indicator::before {
      top: -22px; border-bottom-right-radius: 22px;
      box-shadow: 8px 8px 0 8px var(--canvas);
    }
    .nav-indicator::after {
      bottom: -22px; border-top-right-radius: 22px;
      box-shadow: 8px -8px 0 8px var(--canvas);
    }
    .nav-btn {
      position: relative; z-index: 1; height: 43px;
      display: flex; align-items: center; gap: 10px;
      padding: 0 16px; border-radius: 26px 0 0 26px;
      cursor: pointer; font-weight: 600; font-size: 13.5px;
      color: rgba(255,255,255,0.78); transition: color .2s ease;
    }
    .nav-btn:hover { color: #fff; }
    .nav-btn.active { color: var(--teal-deep); font-weight: 700; }
    .side-foot { padding-right: 18px; font-size: 11.5px; color: rgba(255,255,255,0.72); }
    .main { flex: 1; padding: 20px 24px; min-width: 0; display: flex; flex-direction: column; gap: 14px; height: 100vh; overflow-y: auto; }
    .pill-bar {
      background: var(--surface); border-radius: 20px; padding: 14px 16px;
      box-shadow: 0 8px 24px rgba(15, 20, 19, 0.05);
    }
    .row { display: flex; gap: 10px; flex-wrap: wrap; align-items: flex-end; }
    .col { flex: 1; min-width: 140px; }
    label { display: block; font-size: 11px; font-weight: 600; color: var(--muted); margin-bottom: 4px; text-transform: uppercase; letter-spacing: .4px; }
    input, select {
      width: 100%; padding: 10px 12px; border-radius: 12px;
      border: 1px solid var(--border); background: #F8FAFC; color: var(--ink);
      font-size: 13.5px; font-family: inherit;
    }
    input:focus { outline: none; border-color: var(--teal); background: #fff; }
    button {
      background: var(--gold); color: #fff; border: none;
      padding: 11px 18px; border-radius: 22px; font-weight: 700;
      cursor: pointer; font-size: 13.5px; font-family: inherit; white-space: nowrap;
      transition: background .15s ease;
    }
    button:hover { background: var(--gold-hover); }
    button.teal { background: var(--teal); }
    button.teal:hover { background: var(--teal-deep); }
    button.ghost { background: #E2ECEA; color: var(--teal-deep); padding: 7px 13px; font-size: 12px; }
    .split { display: grid; grid-template-columns: 1.65fr 1fr; gap: 16px; align-items: start; }
    .scroll-box { max-height: 360px; overflow-y: auto; padding-right: 4px; }
    .stack-col { display: flex; flex-direction: column; gap: 16px; }
    .topbar { display: flex; justify-content: space-between; align-items: center; gap: 12px; flex-wrap: wrap; }
    .stat-grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 12px; margin-top: 12px; }
    .stat-box { background: #F8FAFC; border: 1px solid var(--border); border-radius: 14px; padding: 12px 14px; }
    .stat-lbl { font-size: 11px; font-weight: 600; color: var(--muted); text-transform: uppercase; letter-spacing: .4px; }
    .stat-val { font-size: 15px; font-weight: 700; color: var(--ink); margin-top: 4px; }
    .dup-item {
      display: flex; justify-content: space-between; align-items: center; gap: 10px;
      padding: 10px 12px; border-radius: 12px; background: #F8FAFC;
      border: 1px solid var(--border); margin-top: 8px;
    }
    .dup-name { font-size: 13.5px; font-weight: 600; color: var(--ink); }
    .dup-time { font-size: 12px; color: var(--muted); margin-top: 2px; }
    .dup-amt { font-size: 14px; font-weight: 700; color: var(--ink); white-space: nowrap; }
    .kpi-strip { display: grid; grid-template-columns: repeat(4, 1fr); gap: 14px; margin-bottom: 16px; }
    .kpi-card {
      background: var(--surface); border-radius: 18px; padding: 14px 16px;
      box-shadow: 0 8px 24px rgba(15, 20, 19, 0.05);
    }
    .kpi-card .stat-val { font-size: 21px; font-weight: 800; font-family: 'Plus Jakarta Sans', sans-serif; margin-top: 5px; }
    .mix-bar {
      height: 10px; border-radius: 9999px; background: #E2E8F0;
      overflow: hidden; display: flex; margin: 10px 0 8px;
    }
    .mix-seg { height: 100%; transition: width .35s ease; }
    .txn-row {
      display: flex; justify-content: space-between; align-items: center; gap: 10px;
      padding: 10px 2px; border-bottom: 1px solid #EEF2F6;
    }
    .txn-row:last-child { border-bottom: none; }
    .tag-pill {
      display: inline-block; padding: 2px 8px; border-radius: 9999px;
      font-size: 10.5px; font-weight: 700; margin-right: 6px;
    }
    .tag-need { background: #DBEAFE; color: #1D4ED8; }
    .tag-want { background: #FEF3C7; color: #B45309; }
    .tag-saving { background: #CCFBF1; color: #0F766E; }
    .tag-credit { background: #DCFCE7; color: #15803D; }
    .tag-other { background: #E2E8F0; color: #475569; }
    .alert-pill {
      display: inline-flex; align-items: center; gap: 6px;
      padding: 6px 12px; border-radius: 9999px; font-size: 12px; font-weight: 700;
      background: rgba(212, 155, 53, 0.22); color: #FDE68A;
      cursor: pointer; border: 1px solid rgba(212, 155, 53, 0.45);
    }
    .card {
      background: var(--surface); border-radius: 20px; padding: 18px;
      box-shadow: 0 8px 24px rgba(15, 20, 19, 0.05);
    }
    .teal-card {
      background: linear-gradient(160deg, var(--teal) 0%, var(--teal-dark) 100%);
      color: #fff; border-radius: 20px; padding: 20px;
      box-shadow: 0 12px 28px rgba(15, 118, 110, 0.25);
    }
    .kpi-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; margin-top: 12px; }
    .kpi { background: rgba(255,255,255,0.11); border-radius: 14px; padding: 10px 12px; }
    .kpi-lbl { font-size: 11px; color: rgba(255,255,255,0.75); }
    .kpi-val { font-size: 20px; font-weight: 800; font-family: 'Plus Jakarta Sans', sans-serif; margin-top: 2px; }
    .chips { display: flex; gap: 6px; flex-wrap: wrap; margin: 10px 0 6px; }
    .chip {
      padding: 6px 12px; border-radius: 18px; font-size: 12px; font-weight: 600;
      background: #EEF3F2; color: var(--muted); cursor: pointer; border: none;
    }
    .chip.active { background: var(--teal); color: #fff; }
    .table-wrap { max-height: 390px; overflow-y: auto; margin-top: 6px; }
    table { width: 100%; border-collapse: collapse; font-size: 13px; }
    th { position: sticky; top: 0; background: #fff; color: var(--muted); font-size: 11px; text-transform: uppercase; letter-spacing: .4px; }
    th, td { text-align: left; padding: 9px 6px; border-bottom: 1px solid var(--border); }
    .pill {
      display: inline-block; padding: 4px 10px; border-radius: 20px;
      font-size: 12px; font-weight: 700; background: var(--mint); color: var(--teal-deep);
    }
    .muted { color: var(--muted); font-size: 12px; }
    .hidden { display: none !important; }
    .ok { color: var(--ok); font-weight: 700; }
    .bad { color: var(--bad); font-weight: 700; }
    @media (max-width: 860px) {
      body { padding: 0; }
      .shell { flex-direction: column; border-radius: 0; height: auto; min-height: 100vh; }
      .main { height: auto; overflow-y: visible; }
      .sidebar { width: 100%; padding: 14px 16px; }
      .nav { flex-direction: row; flex-wrap: wrap; gap: 6px; }
      .nav-indicator { display: none; }
      .nav-btn { border-radius: 18px; padding: 8px 12px; height: auto; }
      .nav-btn.active { background: var(--canvas); }
      .split, .stat-grid, .kpi-strip { grid-template-columns: 1fr; }
      .login-card { flex-direction: column; }
      .login-left, .login-right { width: 100%; padding: 28px 24px; }
      .login-left { background: #F6F8F7; }
      .login-form-box { margin: 12px auto; max-width: 340px; }
      .login-bg-wave { display: none; }
    }
    .login-wrap {
      width: 100%; margin: 0; min-height: 100vh;
      background: linear-gradient(160deg, var(--teal-deep) 0%, var(--teal-dark) 100%);
      overflow: hidden; display: flex; position: relative;
    }
    .login-bg-wave {
      position: absolute; inset: 0; width: 100%; height: 100%;
      pointer-events: none; z-index: 0;
    }
    .login-left {
      position: relative; z-index: 1;
      width: 58%; padding: 36px 44px;
      display: flex; flex-direction: column; justify-content: space-between;
    }
    .login-right {
      position: relative; z-index: 1;
      width: 42%; color: #fff; padding: 48px 56px 36px 24px;
      display: flex; flex-direction: column; justify-content: space-between;
    }
    .login-form-box { width: 100%; max-width: 300px; margin: auto 12px auto auto; }
    .login-right label { color: #d6e4df; margin-top: 14px; font-size: 12px; }
    .login-right input {
      background: rgba(15, 20, 19, 0.38); border: 1.5px solid transparent;
      color: #fff; border-radius: 9999px; padding: 11px 18px; font-size: 13.5px;
    }
    .login-right input::placeholder { color: rgba(255,255,255,0.45); }
    .login-right input:focus { border-color: #4FB3A9; background: rgba(15, 20, 19, 0.55); }
    .login-btn {
      margin-top: 22px; width: 100%; padding: 12px; border-radius: 9999px;
      background: #4FB3A9; color: #083B37; font-weight: 800; font-size: 14px;
    }
    .login-btn:hover { background: var(--mint); }
  </style>
</head>
<body>
<div id="loginScreen" class="login-wrap login-card">
  <svg class="login-bg-wave" viewBox="0 0 960 580" preserveAspectRatio="none" aria-hidden="true">
    <path d="M 0,0 L 382,0 C 402,160 618,220 606,395 C 598,500 545,545 480,580 L 0,580 Z" fill="#F6F8F7"/>
  </svg>
  <div class="login-left">
    <div style="display:flex;align-items:center;gap:10px;">
      <div class="logo" style="width:40px;height:40px;font-size:18px;">K</div>
      <div>
        <div style="font-family:'Plus Jakarta Sans',sans-serif;font-weight:800;font-size:16px;color:var(--ink);">kanakkan</div>
        <div style="font-size:11px;color:var(--muted);">Personal CFO &amp; ML Lab</div>
      </div>
    </div>
    <div style="text-align:center;padding:12px 0;">
      <svg viewBox="0 0 360 250" width="330" height="230" aria-hidden="true">
        <path d="M72,82 C108,58 128,22 178,20 C228,18 272,52 292,92 C314,136 322,190 282,218 C242,244 188,232 146,240 C102,248 56,232 40,188 C24,142 32,108 72,82 Z" fill="#DCEEEB"/>
        <ellipse cx="176" cy="136" rx="92" ry="52" transform="rotate(-6 176 136)" fill="#BDDCD6" opacity="0.7"/>
        <circle cx="84" cy="36" r="13" fill="#E3F0EE"/>
        <circle cx="305" cy="168" r="16" fill="#E3F0EE"/>
        <rect x="96" y="128" width="32" height="58" rx="9" fill="#0F766E"/>
        <rect x="142" y="96" width="32" height="90" rx="9" fill="#0B4F4A"/>
        <rect x="188" y="66" width="32" height="120" rx="9" fill="#D49B35"/>
        <path d="M100,114 L156,82 L204,56 L246,36" fill="none" stroke="#083B37" stroke-width="4.5" stroke-linecap="round"/>
        <circle cx="246" cy="36" r="8" fill="#D49B35"/>
        <circle cx="256" cy="162" r="26" fill="#0F766E"/>
        <text x="256" y="170" text-anchor="middle" fill="#fff" font-size="25" font-weight="800" font-family="Plus Jakarta Sans,sans-serif">₹</text>
      </svg>
      <h3 style="color:var(--ink);margin-top:2px;font-size:20px;">Smart Money Clarity</h3>
      <div class="muted" style="max-width:300px;margin:6px auto 0;">100% real Supabase data • Encrypted per-user ML classifier &amp; Goal forecaster.</div>
    </div>
    <div class="muted">Zero raw SMS uploaded • Row-Level Security</div>
  </div>
  <div class="login-right">
    <div style="height:12px;"></div>
    <div class="login-form-box">
      <h2 style="font-size:34px;margin-bottom:6px;">Login</h2>
      <div style="font-size:12.5px;color:rgba(255,255,255,0.75);margin-bottom:16px;">Sign in with your Kanakkan account</div>
      <label>Supabase Email</label>
      <input id="email" type="email" placeholder="Enter your email" />
      <label>Password</label>
      <input id="password" type="password" placeholder="Enter your password" onkeydown="if(event.key==='Enter')syncAndTrain()" />
      <button class="login-btn" onclick="syncAndTrain()">Login &amp; Sync</button>
      <div id="loginStatus" style="margin-top:12px;font-size:12.5px;color:#CCFBF1;min-height:18px;"></div>
    </div>
    <div style="text-align:right;font-size:11px;color:rgba(255,255,255,0.6);">Kanakkan CFO Lab • Encrypted Storage</div>
  </div>
</div>

<div id="appShell" class="shell hidden">
  <aside class="sidebar">
    <div>
      <div class="brand">
        <div class="logo">K</div>
        <div>
          <div style="font-family:'Plus Jakarta Sans',sans-serif;font-weight:800;font-size:17px;">kanakkan</div>
          <div style="font-size:11px;opacity:.75;">CFO & ML Lab</div>
        </div>
      </div>
      <div class="user-box">
        <div id="sideEmail" class="user-email">Not signed in</div>
        <div id="sideBal" class="user-bal">₹—</div>
        <div id="sideGoal" style="font-size:11px;color:#CCFBF1;margin-top:2px;">Goal: ₹—</div>
      </div>
      <nav class="nav">
        <div id="navIndicator" class="nav-indicator"></div>
        <div id="tabBtn0" class="nav-btn active" onclick="switchTab(0)">Home</div>
        <div id="tabBtn1" class="nav-btn" onclick="switchTab(1)">ML Scorecard</div>
        <div id="tabBtn2" class="nav-btn" onclick="switchTab(2)">CFO Planner</div>
        <div id="tabBtn3" class="nav-btn" onclick="switchTab(3)">Monitor & Audit</div>
      </nav>
    </div>
    <div class="side-foot">
      <div id="syncStatus">Ready</div>
    </div>
  </aside>

  <main class="main">
    <div class="topbar">
      <h2 id="pageTitle" style="font-size:21px;color:var(--ink);">Home Overview</h2>
      <div style="display:flex;gap:8px;">
        <button class="ghost" onclick="syncAndTrain()">↻ Re-Sync</button>
        <button class="ghost" onclick="signOutUi()">Sign Out</button>
      </div>
    </div>

    <div id="tab0">
      <div class="kpi-strip">
        <div class="kpi-card"><div class="stat-lbl">Total Balance</div><div id="homeTotalBal" class="stat-val">₹—</div></div>
        <div class="kpi-card"><div class="stat-lbl">Tagged Spend</div><div id="homeSpendTotal" class="stat-val">₹—</div></div>
        <div class="kpi-card"><div class="stat-lbl">Savings Goal</div><div id="homeGoal" class="stat-val">₹—</div></div>
        <div class="kpi-card"><div class="stat-lbl">ML Accuracy</div><div id="homeMlAcc" class="stat-val">—</div></div>
      </div>

      <div class="split">
        <div class="card">
          <div style="padding-bottom:12px;border-bottom:1px solid #EEF2F6;margin-bottom:10px;">
            <div class="row" style="justify-content:space-between;align-items:center;">
              <h3>Spending Mix</h3>
              <span id="homeMix" class="muted">Need: ₹0 • Want: ₹0 • Saving: ₹0</span>
            </div>
            <div class="mix-bar">
              <div id="mixBarNeed" class="mix-seg" style="width:0%;background:#0F766E;"></div>
              <div id="mixBarWant" class="mix-seg" style="width:0%;background:#D49B35;"></div>
              <div id="mixBarSaving" class="mix-seg" style="width:0%;background:#5EEAD4;"></div>
            </div>
          </div>

          <div class="row" style="justify-content:space-between;align-items:center;">
            <h3>Recent Activity</h3>
            <span id="homeTxnMeta" class="muted">Latest synced transactions</span>
          </div>
          <div id="homeRecentList" class="scroll-box" style="max-height:270px;margin-top:6px;">
            <div class="muted">No transactions synced yet.</div>
          </div>
        </div>

        <div class="teal-card">
          <div style="font-size:11px;text-transform:uppercase;letter-spacing:.7px;opacity:.8;">Account &amp; Alerts</div>
          <div class="kpi-grid">
            <div class="kpi"><div class="kpi-lbl">Cash Wallet</div><div id="homeCash" class="kpi-val">₹—</div></div>
            <div class="kpi"><div class="kpi-lbl">Bank Accounts</div><div id="homeBank" class="kpi-val">₹—</div></div>
          </div>
          <div style="margin-top:16px;padding-top:14px;border-top:1px solid rgba(255,255,255,0.16);">
            <div style="font-size:12px;opacity:.85;margin-bottom:8px;">Data Health</div>
            <button id="homeAlertPill" class="alert-pill" onclick="switchTab(3)">Checking cloud audit...</button>
          </div>
          <div style="display:flex;gap:8px;margin-top:18px;">
            <button style="flex:1;" onclick="switchTab(1)">Open ML Lab</button>
            <button class="ghost" style="flex:1;" onclick="switchTab(2)">Open CFO</button>
          </div>
        </div>
      </div>
    </div>

    <div id="tab1" class="hidden">
      <div class="pill-bar" style="margin-bottom:16px;">
        <div class="row">
          <div class="col" style="flex:1.6;">
            <label>Test New Spend — Payee</label>
            <input id="pPayee" placeholder="e.g. Kailash Cafe" />
          </div>
          <div class="col">
            <label>Amount (₹)</label>
            <input id="pAmt" type="number" value="104" />
          </div>
          <div class="col">
            <label>Hour (0–23)</label>
            <input id="pHour" type="number" value="16" min="0" max="23" />
          </div>
          <div>
            <button id="predictBtn" onclick="testPredict()">Predict</button>
          </div>
        </div>
      </div>

      <div class="split">
        <div class="card">
          <div class="row" style="justify-content:space-between;align-items:center;">
            <h3>Verification Scorecard</h3>
            <div style="display:flex;align-items:center;gap:10px;flex-wrap:wrap;">
              <span id="scoreSummary" class="muted">Click "Login &amp; Sync" to load or train on your real Supabase transactions.</span>
              <button class="ghost" style="padding:6px 12px;font-size:12px;" onclick="forceRetrain()">↻ Retrain</button>
            </div>
          </div>
          <div class="chips">
            <button class="chip active" onclick="setScoreFilter('all', this)">All</button>
            <button class="chip" onclick="setScoreFilter('errors', this)">✗ Mismatches</button>
            <button class="chip" onclick="setScoreFilter('need', this)">Need</button>
            <button class="chip" onclick="setScoreFilter('want', this)">Want</button>
            <button class="chip" onclick="setScoreFilter('saving', this)">Saving</button>
          </div>
          <div class="table-wrap">
            <table id="scoreTable" class="hidden">
              <thead><tr><th>Payee</th><th>Amount</th><th>Actual</th><th>Predicted</th><th>Conf</th><th>Match</th></tr></thead>
              <tbody></tbody>
            </table>
          </div>
        </div>

        <div class="teal-card">
          <div style="font-size:11px;text-transform:uppercase;letter-spacing:.7px;opacity:.8;">Model Health & Live Output</div>
          <div class="kpi-grid">
            <div class="kpi"><div class="kpi-lbl">Accuracy</div><div id="kpiAcc" class="kpi-val">—</div></div>
            <div class="kpi"><div class="kpi-lbl">Macro F1</div><div id="kpiF1" class="kpi-val">—</div></div>
            <div class="kpi"><div class="kpi-lbl">Tagged Debits</div><div id="kpiTagged" class="kpi-val">—</div></div>
            <div class="kpi"><div class="kpi-lbl">Mismatches</div><div id="kpiMiss" class="kpi-val">—</div></div>
          </div>
          <div style="margin-top:16px;padding-top:14px;border-top:1px solid rgba(255,255,255,0.16);">
            <div style="font-size:12px;opacity:.85;margin-bottom:6px;">Live Prediction Result</div>
            <div id="predResult" style="font-size:14px;color:#CCFBF1;">Enter a payee above and click Predict.</div>
          </div>
        </div>
      </div>
    </div>

    <div id="tab2" class="hidden">
      <div class="stack-col">
        <div id="cfoGoal" class="card">
          <h3>Mode 1: Buy a Goal (Bike / Laptop / Phone)</h3>
          <div class="row" style="margin-top:10px;">
            <div class="col"><label>Item Name</label><input id="gItem" value="Bike" /></div>
            <div class="col"><label>Target Price (₹)</label><input id="gPrice" type="number" value="150000" /></div>
          </div>
          <div class="row" style="margin-top:10px;">
            <div class="col"><label>Already Saved (₹)</label><input id="gSaved" type="number" value="0" /></div>
            <div class="col"><label>Monthly Saving (₹)</label><input id="gMonthly" type="number" value="5000" /></div>
          </div>
          <div class="row" style="margin-top:10px;">
            <div class="col"><label>RD Return %</label><input id="gRet" type="number" value="7" step="0.5" /></div>
            <div class="col"><label>Inflation %</label><input id="gInf" type="number" value="0" step="0.5" /></div>
            <div class="col"><label>Daily Cut (₹)</label><input id="gCut" type="number" value="50" /></div>
          </div>
          <div style="margin-top:14px;"><button onclick="runGoal()">Calculate Goal Timeline</button></div>
          <div id="goalOut" style="margin-top:12px;"></div>
        </div>

        <div id="cfoWealth" class="card">
          <h3>Mode 2: Grow Wealth (Benchmarks &amp; ETF)</h3>
          <div class="row" style="margin-top:10px;">
            <div class="col"><label>Monthly Saving (₹)</label><input id="wMonthly" type="number" value="5000" /></div>
            <div class="col"><label>Years</label><input id="wYears" type="number" value="5" /></div>
          </div>
          <div class="row" style="margin-top:10px;">
            <div class="col"><label>SIP Return %</label><input id="wSip" type="number" value="12" step="0.5" /></div>
            <div class="col"><label>Lump Sum (₹)</label><input id="wAvail" type="number" value="10000" /></div>
          </div>
          <div style="margin-top:14px;"><button class="teal" onclick="runWealth()">Compare Wealth + Live ETF Rates</button></div>
          <div id="wealthOut" style="margin-top:12px;"></div>
        </div>
      </div>
    </div>

    <div id="tab3" class="hidden">
      <section class="card" style="margin-bottom:14px">
        <div class="row" style="justify-content:space-between;align-items:center">
          <h3>Error history</h3>
          <select aria-label="Filter errors" id="diagFilter" onchange="renderDiagnostics()">
            <option value="all">All events</option><option value="open">Unresolved</option>
            <option value="closed">Resolved</option>
          </select>
        </div>
        <div id="diagMeta" class="muted" role="status">Refresh Monitor to load errors.</div>
        <div id="diagRows" style="max-height:440px;overflow:auto;overflow-wrap:anywhere"></div>
      </section>

      <div class="card" style="margin-bottom:14px;">
        <div class="row" style="justify-content:space-between;align-items:center;">
          <div>
            <h3>Capture & Sync Health (Read-Only)</h3>
            <div id="monSyncMeta" class="muted">Click "Sync & Train Real Data" or Refresh to inspect cloud state.</div>
          </div>
          <button class="teal" onclick="loadMonitor()">Refresh Monitor</button>
        </div>
        <div id="monHealth" style="margin-top:10px;"></div>
      </div>
      <div class="split">
        <div class="card">
          <h3>Feature Usage (Local IST Days: Used vs Unused)</h3>
          <div id="monUsage" class="muted scroll-box" style="max-height:290px;margin-top:8px;">No data loaded yet.</div>
        </div>
        <div class="card">
          <h3>Cloud Balance &amp; Data Audit (Read-Only)</h3>
          <div id="monAudit" class="muted scroll-box" style="max-height:290px;margin-top:8px;">No data loaded yet.</div>
        </div>
      </div>
    </div>
  </main>
</div>

<script>
  const hasEnv = __HAS_ENV_CREDS__;
  let lastScorecard = null;
  let activeScoreFilter = 'all';

  function creds() {
    const email = document.getElementById('email').value.trim();
    const password = document.getElementById('password').value;
    return (email && password) ? { email, password } : {};
  }
  function signOutUi() {
    resetDiagnostics();
    session = null;
    pendingAuth = null;
    document.getElementById('password').value = '';
    document.getElementById('loginStatus').textContent = '';
    document.getElementById('appShell').classList.add('hidden');
    document.getElementById('loginScreen').classList.remove('hidden');
  }
  function moveNavIndicator() {
    const active = document.querySelector('.nav-btn.active');
    const ind = document.getElementById('navIndicator');
    if (active && ind) ind.style.transform = `translateY(${active.offsetTop}px)`;
  }
  const _PAGE_TITLES = [
    'Home Overview',
    'ML Scorecard & Predictor',
    'CFO Planner (Goal & Wealth)',
    'Monitor & Audit'
  ];
  function switchTab(n) {
    if (n === 3 && session) void loadDiagnostics();
    for (let i = 0; i <= 3; i++) {
      document.getElementById('tab' + i).classList.toggle('hidden', i !== n);
      document.getElementById('tabBtn' + i).classList.toggle('active', i === n);
    }
    document.getElementById('pageTitle').textContent = _PAGE_TITLES[n] || 'Home Overview';
    moveNavIndicator();
  }
  // Only interpolate text or quoted class names. Keep all markup static.
  function markup(parts, ...values) {
    const entities = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
    return values.reduce((html, value, i) =>
      html + String(value).replace(/[&<>"']/g, c => entities[c]) + parts[i + 1], parts[0]);
  }
  function setScoreFilter(filter, btn) {
    activeScoreFilter = filter;
    btn.parentElement.querySelectorAll('.chip').forEach(c => c.classList.remove('active'));
    btn.classList.add('active');
    if (lastScorecard) renderScorecard(lastScorecard);
  }
  function renderScorecard(d) {
    lastScorecard = d;
    const sum = document.getElementById('scoreSummary');
    const tbl = document.getElementById('scoreTable');
    const tbody = tbl.querySelector('tbody');
    tbody.replaceChildren();
    if (d.status !== 'trained') {
      sum.textContent = d.message || 'Not trained yet.';
      tbl.classList.add('hidden');
      return;
    }
    document.getElementById('kpiAcc').textContent = d.accuracy_pct + '%';
    const homeAcc = document.getElementById('homeMlAcc');
    if (homeAcc) homeAcc.textContent = d.accuracy_pct + '%';
    document.getElementById('kpiF1').textContent = d.macro_f1_pct != null ? d.macro_f1_pct + '%' : '—';
    document.getElementById('kpiTagged').textContent = String(d.tagged_debits_count);
    document.getElementById('kpiMiss').textContent = String(d.tested_count - d.matched_count);
    const stateLabel = d.model_reused ? 'Reused saved model' : 'Trained on real data';
    const trainedLabel = d.trained_at ? fmtTs(d.trained_at) : 'Unknown';
    sum.innerHTML = markup`${stateLabel} (${trainedLabel}) • ${d.matched_count}/${d.tested_count} matched • ${d.evaluation_method}`;
    tbl.classList.remove('hidden');
    const rows = d.rows.filter(r => {
      if (activeScoreFilter === 'errors') return !r.match;
      if (activeScoreFilter === 'need' || activeScoreFilter === 'want' || activeScoreFilter === 'saving') return r.actual === activeScoreFilter;
      return true;
    });
    for (const r of rows) {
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
    const lst = document.getElementById('loginStatus');
    st.textContent = 'Signing in & syncing real data...';
    lst.textContent = 'Signing in & syncing real data...';
    try {
      if (pendingAuth) await pendingAuth;
      if (creds().email || (session && document.getElementById('email').value.trim().toLowerCase() !== session.email && !hasEnv)) session = null;
      await ensureAuth();
      const [trRes, snRes] = await Promise.all([
        authFetch('/api/model/ensure', { method:'POST', body: JSON.stringify({}) }),
        authFetch('/api/snapshot', { method:'POST', body: JSON.stringify({}) })
      ]);
      const tr = await trRes.json();
      const sn = await snRes.json();
      if (!trRes.ok) throw new Error(tr.detail || 'Model check failed');
      if (!snRes.ok) throw new Error(sn.detail || 'Snapshot sync failed');
      renderScorecard(tr);
      document.getElementById('sideEmail').textContent = sn.email;
      document.getElementById('sideBal').textContent = '₹' + sn.total_balance_inr.toLocaleString('en-IN');
      document.getElementById('sideGoal').textContent = `Goal: ₹${sn.savings_goal_inr} • ${sn.transactions_count} txns`;
      const modelState = tr.model_reused ? 'Model reused' : 'Model trained';
      st.textContent = `Synced ${sn.transactions_count} txns • ${modelState} (${fmtTs(tr.trained_at)})`;
      renderHome(sn);
      document.getElementById('loginScreen').classList.add('hidden');
      document.getElementById('appShell').classList.remove('hidden');
      switchTab(0);
      if (sn.savings_goal_inr > 0) {
        document.getElementById('gMonthly').value = sn.savings_goal_inr;
        document.getElementById('wMonthly').value = sn.savings_goal_inr;
      }
      if (sn.allocated_saving_inr > 0) document.getElementById('gSaved').value = sn.allocated_saving_inr;
      if (sn.total_balance_inr > 0) document.getElementById('wAvail').value = sn.total_balance_inr;
      loadMonitor();
    } catch (e) {
      st.textContent = 'Error: ' + e.message;
      lst.textContent = 'Error: ' + e.message;
    }
  }
  async function forceRetrain() {
    const st = document.getElementById('syncStatus');
    st.textContent = 'Retraining model on real data...';
    try {
      const trRes = await authFetch('/api/train', { method:'POST', body: JSON.stringify({}) });
      const tr = await trRes.json();
      if (!trRes.ok) throw new Error(tr.detail || 'Train failed');
      renderScorecard(tr);
      st.textContent = `Model trained (${fmtTs(tr.trained_at)})`;
    } catch (e) {
      st.textContent = 'Error: ' + e.message;
    }
  }
  function renderHome(sn) {
    document.getElementById('homeTotalBal').textContent = '₹' + sn.total_balance_inr.toLocaleString('en-IN');
    document.getElementById('homeGoal').textContent = '₹' + sn.savings_goal_inr.toLocaleString('en-IN');
    document.getElementById('homeCash').textContent = '₹' + (sn.cash_balance_inr ?? 0).toLocaleString('en-IN');
    document.getElementById('homeBank').textContent = '₹' + (sn.bank_balance_inr ?? 0).toLocaleString('en-IN');
    const mix = sn.bucket_totals_inr || {};
    const needV = mix.need || 0, wantV = mix.want || 0, savV = mix.saving || 0;
    document.getElementById('homeSpendTotal').textContent = '₹' + (needV + wantV).toLocaleString('en-IN');
    document.getElementById('homeMix').textContent =
      `Need: ₹${needV.toLocaleString('en-IN')} • Want: ₹${wantV.toLocaleString('en-IN')} • Saving: ₹${savV.toLocaleString('en-IN')}`;
    const mixSum = needV + wantV + savV;
    document.getElementById('mixBarNeed').style.width = mixSum > 0 ? (needV / mixSum * 100).toFixed(1) + '%' : '0%';
    document.getElementById('mixBarWant').style.width = mixSum > 0 ? (wantV / mixSum * 100).toFixed(1) + '%' : '0%';
    document.getElementById('mixBarSaving').style.width = mixSum > 0 ? (savV / mixSum * 100).toFixed(1) + '%' : '0%';
    document.getElementById('homeTxnMeta').textContent = `Showing latest ${(sn.recent_transactions || []).length} of ${sn.transactions_count}`;
    let html = '';
    for (const t of (sn.recent_transactions || [])) {
      const sign = t.type === 'credit' ? '+' : '−';
      const cls = t.type === 'credit' ? 'ok' : '';
      const tag = (t.bucket || t.type).toLowerCase();
      const tagCls = tag === 'need' ? 'tag-need' : (tag === 'want' ? 'tag-want' : (tag === 'saving' ? 'tag-saving' : (tag === 'credit' ? 'tag-credit' : 'tag-other')));
      html += markup`<div class="txn-row">
        <div>
          <div class="dup-name">${t.payee}</div>
          <div class="dup-time"><span class="tag-pill ${tagCls}">${tag.toUpperCase()}</span>${t.source} • ${fmtTs(t.timestamp)}</div>
        </div>
        <div class="dup-amt ${cls}">${sign}₹${t.amount_inr.toLocaleString('en-IN')}</div>
      </div>`;
    }
    document.getElementById('homeRecentList').innerHTML = html || '<div class="muted">No transactions synced yet.</div>';
  }
  const _FIELD_ERROR_MESSAGES = {
    payee: 'Please enter a payee name.',
    amount_inr: 'Please enter an amount greater than zero.',
    hour: 'Please enter an hour between 0 and 23.',
    monthly_saving: 'Please enter a monthly saving amount of 0 or more.',
    years: 'Please enter a duration between 1 and 50 years.',
    initial_amount: 'Please enter a lump sum amount of 0 or more.',
    custom_sip_pct: 'Please enter a SIP return between 0% and 100%.',
    available_for_units: 'Please enter a valid amount of 0 or more.'
  };
  function setBadMessage(el, message) {
    if (!el) return;
    if (typeof document.createElement === 'function' && typeof el.replaceChildren === 'function') {
      const span = document.createElement('span');
      span.className = 'bad';
      span.textContent = message;
      el.replaceChildren(span);
      return;
    }
    el.innerHTML = markup`<span class="bad">${message}</span>`;
  }
  function _formatValidationItem(err) {
    if (typeof err === 'string') return err.trim();
    if (!err || typeof err !== 'object') return '';
    if (Array.isArray(err.loc)) {
      for (let i = err.loc.length - 1; i >= 0; i--) {
        const part = err.loc[i];
        if (typeof part === 'string' && _FIELD_ERROR_MESSAGES[part]) {
          return _FIELD_ERROR_MESSAGES[part];
        }
      }
    }
    if (typeof err.msg === 'string' && err.msg.trim()) {
      return err.msg.trim().replace(/^Value error,\\s*/i, '');
    }
    return '';
  }
  function formatApiError(payload, fallback = 'Request failed. Please check your input and try again.') {
    if (typeof payload === 'string') return payload.trim() || fallback;
    if (!payload || typeof payload !== 'object') return fallback;
    const detail = payload.detail !== undefined ? payload.detail : (payload.message !== undefined ? payload.message : payload);
    if (typeof detail === 'string') return detail.trim() || fallback;
    if (Array.isArray(detail)) {
      const seen = new Set();
      const msgs = [];
      for (const item of detail) {
        const formatted = _formatValidationItem(item);
        if (formatted && !seen.has(formatted)) {
          seen.add(formatted);
          msgs.push(formatted);
        }
      }
      return msgs.length ? msgs.join(' ') : fallback;
    }
    if (detail && typeof detail === 'object') {
      const single = _formatValidationItem(detail);
      if (single) return single;
    }
    return fallback;
  }
  async function readErrorResponse(res, fallback = 'Request failed. Please try again.') {
    try {
      const text = typeof res.text === 'function' ? await res.text() : '';
      if (text) {
        try {
          return formatApiError(JSON.parse(text), fallback);
        } catch (_) {
          return fallback;
        }
      }
      if (typeof res.json === 'function') {
        return formatApiError(await res.json(), fallback);
      }
    } catch (_) {}
    return fallback;
  }
  async function testPredict() {
    const out = document.getElementById('predResult');
    const btn = document.getElementById('predictBtn');
    out.textContent = '';

    const payee = String(document.getElementById('pPayee').value ?? '').trim();
    const rawAmt = String(document.getElementById('pAmt').value ?? '').trim();
    const rawHour = String(document.getElementById('pHour').value ?? '').trim();

    if (!payee) {
      setBadMessage(out, 'Please enter a payee name.');
      return;
    }
    const amountInr = Number(rawAmt);
    if (!rawAmt || !Number.isFinite(amountInr) || amountInr <= 0) {
      setBadMessage(out, 'Please enter an amount greater than zero.');
      return;
    }
    const hour = Number(rawHour);
    if (!rawHour || !Number.isInteger(hour) || hour < 0 || hour > 23) {
      setBadMessage(out, 'Please enter an hour between 0 and 23.');
      return;
    }

    if (btn) btn.disabled = true;
    out.textContent = 'Predicting...';
    try {
      await ensureAuth();
      const res = await authFetch('/api/predict', {
        method:'POST',
        body: JSON.stringify({
          payee,
          amount_inr: amountInr,
          hour
        })
      });
      if (!res.ok) {
        const errMsg = await readErrorResponse(res, 'Could not predict category. Please try again.');
        setBadMessage(out, errMsg);
        return;
      }
      let d;
      try {
        d = await res.json();
      } catch (_) {
        setBadMessage(out, 'Received an unexpected response from the server.');
        return;
      }
      const probs = Object.entries(d.probabilities || {})
        .sort((a, b) => b[1] - a[1])
        .map(([k, v]) => `${k.toUpperCase()} ${v}%`)
        .join(' • ');
      out.innerHTML = markup`<span class="pill">Predicted: ${d.predicted_bucket.toUpperCase()} (${d.confidence_pct}%)</span><div style="margin-top:8px;font-size:12.5px;color:#CCFBF1;">${probs}</div>`;
    } catch (e) {
      const msg = (e && typeof e.message === 'string' && e.message.trim() && !/fetch|network|json|unexpected/i.test(e.message))
        ? e.message.trim()
        : 'Unable to reach prediction service. Please try again.';
      setBadMessage(out, msg);
    } finally {
      if (btn) btn.disabled = false;
    }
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
    const lumpSum = Number(document.getElementById('wAvail').value);
    const res = await fetch('/api/forecast/wealth', {
      method:'POST', headers:{'Content-Type':'application/json'},
      body: JSON.stringify({
        monthly_saving: Number(document.getElementById('wMonthly').value),
        years: Number(document.getElementById('wYears').value),
        initial_amount: lumpSum,
        custom_sip_pct: Number(document.getElementById('wSip').value),
        available_for_units: lumpSum
      })
    });
    if (!res.ok) {
      setBadMessage(document.getElementById('wealthOut'), await readErrorResponse(res, 'Invalid wealth projection inputs.'));
      return;
    }
    const d = await res.json();
    let html = markup`<div class="muted" style="margin-bottom:8px;">Total Invested (Lump Sum + SIP): <b>₹${d.wealth.total_invested.toLocaleString('en-IN')}</b></div>`;
    html += markup`<table><thead><tr><th>Benchmark</th><th>Rate</th><th>Projected</th><th>Projected Gain</th><th>Low–High Range</th></tr></thead><tbody>`;
    for (const b of d.wealth.benchmarks) {
      html += markup`<tr><td>${b.name}</td><td>${b.rate_pct}%</td><td><b>₹${b.projected_value.toLocaleString('en-IN')}</b></td><td class="ok">+₹${b.gain.toLocaleString('en-IN')}</td><td class="muted">₹${b.low_estimate.toLocaleString('en-IN')} – ₹${b.high_estimate.toLocaleString('en-IN')}</td></tr>`;
    }
    html += markup`</tbody></table><div class="muted" style="margin-top:6px;">${d.wealth.disclaimer}</div>`;
    const lb = d.live_benchmarks || {};
    const quotes = lb.quotes || [];
    html += markup`<div style="margin-top:12px;"><b>Live Indicative Market Units for ₹${lb.available_inr ?? 0}:</b> <span class="muted">(${lb.status || 'unavailable'})</span></div>`;
    if (quotes.length) {
      for (const q of quotes) {
        if (q.status === 'ok' && q.price_inr !== null && Number.isFinite(q.price_inr)) {
          const tsLabel = q.quote_timestamp ? ` • as of ${fmtTs(q.quote_timestamp)}` : '';
          html += markup`<div class="muted">• ${q.label} (${q.symbol}): ₹${q.price_inr} → ~<b>${q.indicative_units} units</b>${tsLabel}</div>`;
        } else {
          html += markup`<div class="muted">• ${q.label} (${q.symbol}): <b>Market data unavailable</b></div>`;
        }
      }
    } else {
      html += markup`<div class="muted">Market data unavailable</div>`;
    }
    html += markup`<div class="muted">${lb.disclaimer || ''}</div>`;
    document.getElementById('wealthOut').innerHTML = html;
  }
  function fmtTs(ts) {
    if (!ts) return 'Never / Not synced yet';
    try { return new Date(ts).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata' }) + ' IST'; }
    catch (_) { return ts; }
  }
  let diagnosticRows = [], diagRequest = 0;
  function resetDiagnostics() {
    diagRequest++;
    diagnosticRows = [];
    document.getElementById('diagRows')?.replaceChildren?.();
    document.getElementById('diagMeta').textContent = '';
  }
  function eventTime(value) {
    return new Date(value).toLocaleString('en-IN', {timeZone:'Asia/Kolkata',hour12:true});
  }
  function renderDiagnostics() {
    const root = document.getElementById('diagRows');
    root.replaceChildren();
    const filter = document.getElementById('diagFilter').value;
    const visible = diagnosticRows.filter(e => filter === 'all' ||
        (e.resolved ? 'closed' : 'open') === filter);
    const counts = new Map();
    for (const e of visible) {
      const key = e.operation + ' / ' + e.error_class;
      counts.set(key, (counts.get(key) || 0) + 1);
    }
    document.getElementById('diagMeta').textContent = visible.length
      ? visible.length + ' of latest ' + diagnosticRows.length + ' events · IST · Expand for details'
      : 'No matching events in the latest 100.';
    function line(parent, tag, value) {
      const el = document.createElement(tag);
      el.textContent = value;
      parent.appendChild(el);
      return el;
    }
    for (const e of visible) {
      const key = e.operation + ' / ' + e.error_class;
      const box = line(root, 'details', '');
      box.style.padding = '12px 0';
      const summary = line(box, 'summary', (e.resolved ? 'Resolved' : 'Open') +
        ' · ' + eventTime(e.occurred_at) + ' · ' + key + ' (' + counts.get(key) + ')');
      summary.style.cursor = 'pointer';
      line(box, 'p', e.screen + ' · ' + e.lifecycle + ' · Build ' + e.build);
      line(box, 'strong', 'App stack');
      if (!e.frames.length) line(box, 'p', 'No app frame available');
      for (const f of e.frames) line(box, 'div', f);
      line(box, 'h4', 'Activity before the error');
      const list = line(box, 'ol', '');
      for (const a of e.actions) {
        line(list, 'li', eventTime(a?.at) + ' · ' + String(a?.action || 'unknown'));
      }
      const btn = line(box, 'button', e.resolved ? 'Reopen' : 'Mark resolved');
      btn.onclick = async () => {
        btn.disabled = true;
        try {
          const res = await authFetch('/api/diagnostics/' + encodeURIComponent(e.id),
            {method:'PATCH',body:JSON.stringify({resolved:!e.resolved})});
          if (!res.ok) throw Error();
          await loadDiagnostics();
        } catch (_) {
          btn.disabled = false;
          btn.textContent = 'Status update failed. Retry';
        }
      };
    }
  }
  async function loadDiagnostics() {
    resetDiagnostics();
    const request = diagRequest;
    const owner = session?.user_id;
    const meta = document.getElementById('diagMeta');
    meta.textContent = 'Loading error history…';
    try {
      const res = await authFetch('/api/diagnostics', {method:'GET'});
      if (!res.ok) throw Error();
      const rows = await res.json();
      if (request !== diagRequest || !session || session.user_id !== owner) return;
      diagnosticRows = rows;
      renderDiagnostics();
    } catch (_) {
      if (request === diagRequest) meta.textContent = 'Error history unavailable. Refresh to retry.';
    }
  }
  async function loadMonitor() {
    try { await ensureAuth(); } catch (e) {
      document.getElementById('monSyncMeta').innerHTML = markup`<span class="bad">${e.message}</span>`;
      return;
    }
    void loadDiagnostics();
    const res = await authFetch('/api/monitor', {
      method: 'POST', body: JSON.stringify({})
    });
    if (!res.ok) {
      setBadMessage(document.getElementById('monSyncMeta'), await readErrorResponse(res, 'Monitor error.'));
      return;
    }
    const d = await res.json();
    document.getElementById('monSyncMeta').innerHTML = markup`Last synced: <b>${fmtTs(d.last_synced_at)}</b> • <span class="muted">${d.audit.stale_note}</span>`;
    const h = d.capture_health;
    const parsePct = h.parse_success_pct !== null ? `${h.parse_success_pct}% (${h.parsed_count}/${h.parsed_count + h.unreadable_count})` : 'N/A (0/0)';
    document.getElementById('monHealth').innerHTML = markup`
      <div class="stat-grid">
        <div class="stat-box"><div class="stat-lbl">SMS Permission</div><div class="stat-val">${h.sms_permission_granted ? 'Enabled' : 'OFF / Unknown'}</div></div>
        <div class="stat-box"><div class="stat-lbl">Notification Listener</div><div class="stat-val">${h.notif_listener_enabled ? 'Enabled' : 'OFF / Unknown'}</div></div>
        <div class="stat-box"><div class="stat-lbl">Parser Success</div><div class="stat-val">${parsePct}</div></div>
      </div>
      <div class="stat-grid" style="margin-top:10px;">
        <div class="stat-box"><div class="stat-lbl">Listener Bound</div><div class="dup-time" style="font-size:12.5px;color:var(--ink);margin-top:4px;">${fmtTs(h.last_listener_bound_at)}</div></div>
        <div class="stat-box"><div class="stat-lbl">Last SMS Parsed</div><div class="dup-time" style="font-size:12.5px;color:var(--ink);margin-top:4px;">${fmtTs(h.last_sms_parsed_at)}</div></div>
        <div class="stat-box"><div class="stat-lbl">Last UPI Notification</div><div class="dup-time" style="font-size:12.5px;color:var(--ink);margin-top:4px;">${fmtTs(h.last_upi_parsed_at)}</div></div>
      </div>
      <div class="muted" style="margin-top:10px;">${h.hint_note}</div>`;

    let uHtml = markup`<table><thead><tr><th>Feature</th><th>7 Days</th><th>14 Days</th><th>30 Days</th><th>Status</th></tr></thead><tbody>`;
    for (const f of d.feature_usage) {
      uHtml += markup`<tr><td>${f.feature}</td><td>${f.taps_7d}</td><td>${f.taps_14d}</td><td>${f.taps_30d}</td><td class="${f.unused_14d ? 'bad' : 'ok'}">${f.unused_14d ? 'Unused 14d' : 'Active'}</td></tr>`;
    }
    uHtml += markup`</tbody></table>`;
    const da = d.data_activity;
    uHtml += markup`<div class="muted" style="margin-top:10px;">Data activity → Sources: ${JSON.stringify(da.transactions_by_source)} • Rules: ${da.payee_rules_count} • Bills: ${da.recurring_bills_count} • Friend Loans: ${da.friend_loans_count}</div>`;
    document.getElementById('monUsage').innerHTML = uHtml;

    const au = d.audit;
    const pill = document.getElementById('homeAlertPill');
    if (pill) {
      pill.textContent = au.possible_duplicates.length > 0
        ? `${au.possible_duplicates.length} possible duplicates detected →`
        : (au.untagged_debits > 0 ? `${au.untagged_debits} untagged debits →` : 'All accounts clean ✓');
    }
    let aHtml = markup`<table><thead><tr><th>Account</th><th>Type</th><th>Cloud Balance</th></tr></thead><tbody>`;
    for (const a of au.accounts) {
      aHtml += markup`<tr><td>${a.name}</td><td>${a.is_cash ? 'Cash' : 'Bank'}</td><td><b>₹${a.balance_inr.toLocaleString('en-IN')}</b></td></tr>`;
    }
    aHtml += markup`</tbody></table>`;
    aHtml += markup`<div style="display:flex;gap:8px;flex-wrap:wrap;margin-top:12px;">
      <span class="pill">Untagged debits: ${au.untagged_debits}</span>
      <span class="pill">Possible duplicates (≤5m): ${au.possible_duplicates.length}</span>
    </div>`;
    for (const dup of au.possible_duplicates) {
      aHtml += markup`<div class="dup-item">
        <div>
          <div class="dup-name">${dup.payee}</div>
          <div class="dup-time">${fmtTs(dup.timestamp)}</div>
        </div>
        <div class="dup-amt">₹${dup.amount_inr.toLocaleString('en-IN')}</div>
      </div>`;
    }
    document.getElementById('monAudit').innerHTML = aHtml;
  }
</script>
</body>
</html>"""
