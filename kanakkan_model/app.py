"""Kanakkan CFO - Standalone ML Classifier & Goal/Wealth Forecaster Server."""

from __future__ import annotations

import json
import os
from datetime import datetime, timedelta
from typing import Any

import joblib
from fastapi import FastAPI, HTTPException
from fastapi.responses import HTMLResponse
from pydantic import BaseModel

from cfo_engine import (
    fetch_live_benchmarks,
    forecast_goal,
    forecast_wealth_comparison,
)
from supabase_loader import fetch_real_user_snapshot
from train import MODEL_PATH, SCORECARD_PATH, build_feature_text, train_and_verify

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


@app.get("/health")
def health() -> dict[str, str]:
    return {"status": "ok", "service": "kanakkan-cfo"}


@app.get("/api/scorecard")
def get_scorecard() -> dict[str, Any]:
    if SCORECARD_PATH.exists():
        return json.loads(SCORECARD_PATH.read_text(encoding="utf-8"))
    return {"status": "not_trained", "rows": [], "accuracy_pct": None}


@app.post("/api/train")
def api_train(payload: AuthPayload) -> dict[str, Any]:
    try:
        return train_and_verify(email=payload.email, password=payload.password)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@app.post("/api/snapshot")
def api_snapshot(payload: AuthPayload) -> dict[str, Any]:
    try:
        snap = fetch_real_user_snapshot(
            email=payload.email, password=payload.password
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
def api_predict(payload: PredictPayload) -> dict[str, Any]:
    if not MODEL_PATH.exists():
        raise HTTPException(
            status_code=400,
            detail="Model not trained yet. Click 'Sync & Train on Real Data' first.",
        )
    model = joblib.load(MODEL_PATH)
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
    document.getElementById('tabBtn1').classList.toggle('active', n === 1);
    document.getElementById('tabBtn2').classList.toggle('active', n === 2);
  }
  function switchCfoMode(n) {
    document.getElementById('cfoGoal').classList.toggle('hidden', n !== 1);
    document.getElementById('cfoWealth').classList.toggle('hidden', n !== 2);
    document.getElementById('modeBtn1').classList.toggle('active', n === 1);
    document.getElementById('modeBtn2').classList.toggle('active', n === 2);
  }
  function renderScorecard(d) {
    const sum = document.getElementById('scoreSummary');
    const tbl = document.getElementById('scoreTable');
    const tbody = tbl.querySelector('tbody');
    tbody.innerHTML = '';
    if (d.status !== 'trained') {
      sum.textContent = d.message || 'Not trained yet.';
      tbl.classList.add('hidden');
      return;
    }
    sum.innerHTML = `<span class="pill">Accuracy: ${d.accuracy_pct}% (${d.matched_count}/${d.tested_count})</span> &nbsp; ${d.evaluation_method} • Real tagged debits: ${d.tagged_debits_count}`;
    tbl.classList.remove('hidden');
    for (const r of d.rows) {
      tbody.innerHTML += `<tr><td>${r.payee}</td><td>₹${r.amount_inr}</td><td>${r.actual}</td><td>${r.predicted}</td><td>${r.confidence_pct}%</td><td class="${r.match ? 'ok' : 'bad'}">${r.match ? '✓' : '✗'}</td></tr>`;
    }
  }
  async function syncAndTrain() {
    const st = document.getElementById('syncStatus');
    st.textContent = 'Syncing from Supabase & training on real data...';
    try {
      const [trRes, snRes] = await Promise.all([
        fetch('/api/train', { method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify(creds()) }),
        fetch('/api/snapshot', { method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify(creds()) })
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
    } catch (e) {
      st.textContent = 'Error: ' + e.message;
    }
  }
  async function testPredict() {
    const out = document.getElementById('predResult');
    const res = await fetch('/api/predict', {
      method:'POST', headers:{'Content-Type':'application/json'},
      body: JSON.stringify({
        payee: document.getElementById('pPayee').value,
        amount_inr: Number(document.getElementById('pAmt').value || 0),
        hour: Number(document.getElementById('pHour').value || 12)
      })
    });
    const d = await res.json();
    if (!res.ok) { out.innerHTML = `<span class="bad">${d.detail}</span>`; return; }
    out.innerHTML = `<span class="pill">Predicted: ${d.predicted_bucket.toUpperCase()} (${d.confidence_pct}%)</span>`;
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
    document.getElementById('goalOut').innerHTML = `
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
    let html = `<table><thead><tr><th>Benchmark</th><th>Rate</th><th>Projected</th><th>Low–High Range</th></tr></thead><tbody>`;
    for (const b of d.wealth.benchmarks) {
      html += `<tr><td>${b.name}</td><td>${b.rate_pct}%</td><td><b>₹${b.projected_value.toLocaleString('en-IN')}</b></td><td class="muted">₹${b.low_estimate.toLocaleString('en-IN')} – ₹${b.high_estimate.toLocaleString('en-IN')}</td></tr>`;
    }
    html += `</tbody></table><div class="muted" style="margin-top:6px;">${d.wealth.disclaimer}</div>`;
    if (d.live_benchmarks.quotes.length) {
      html += `<div style="margin-top:12px;"><b>Live Indicative Market Units for ₹${d.live_benchmarks.available_inr}:</b></div>`;
      for (const q of d.live_benchmarks.quotes) {
        html += `<div class="muted">• ${q.label} (${q.symbol}): ₹${q.price_inr} → ~<b>${q.indicative_units} units</b></div>`;
      }
      html += `<div class="muted">${d.live_benchmarks.disclaimer}</div>`;
    }
    document.getElementById('wealthOut').innerHTML = html;
  }
  fetch('/api/scorecard').then(r => r.json()).then(renderScorecard);
</script>
</body>
</html>"""
