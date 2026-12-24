"""Pure mathematical forecasting & compounding engine for Kanakkan CFO.

All formulas use consistent end-of-month monthly compounding and ceiling
month rounding. Calculations are illustrative math only, not financial advice.
"""

from __future__ import annotations

import logging
import math
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any

logger = logging.getLogger("kanakkan.cfo")


@dataclass
class GoalForecast:
    item_name: str
    target_price: float
    already_saved: float
    monthly_saving: float
    annual_return_pct: float
    annual_inflation_pct: float
    months_plain: int | None
    months_with_return: int | None
    months_with_boost: int | None
    months_saved_by_boost: int | None
    boost_monthly_saving: float
    inflated_price_at_target: float
    progress_pct: float


def _months_to_reach_goal(
    target: float,
    already_saved: float,
    monthly_deposit: float,
    annual_return_pct: float,
    annual_inflation_pct: float = 0.0,
    max_months: int = 600,
) -> tuple[int | None, float]:
    """Simulates month-by-month end-of-month deposits with optional inflation."""
    if target <= already_saved:
        return 0, target
    if monthly_deposit <= 0 and annual_return_pct <= 0:
        return None, target

    r_month = (annual_return_pct / 100.0) / 12.0
    i_month = (annual_inflation_pct / 100.0) / 12.0

    balance = max(0.0, already_saved)
    current_target = target

    for m in range(1, max_months + 1):
        balance = balance * (1.0 + r_month) + monthly_deposit
        current_target = current_target * (1.0 + i_month)
        if balance >= current_target:
            return m, round(current_target, 2)

    return None, round(current_target, 2)


def forecast_goal(
    item_name: str,
    target_price: float,
    already_saved: float,
    monthly_saving: float,
    annual_return_pct: float = 7.0,
    annual_inflation_pct: float = 0.0,
    extra_daily_cut: float = 50.0,
) -> GoalForecast:
    months_plain, _ = _months_to_reach_goal(
        target=target_price,
        already_saved=already_saved,
        monthly_deposit=monthly_saving,
        annual_return_pct=0.0,
        annual_inflation_pct=annual_inflation_pct,
    )
    months_with_return, inflated_target = _months_to_reach_goal(
        target=target_price,
        already_saved=already_saved,
        monthly_deposit=monthly_saving,
        annual_return_pct=annual_return_pct,
        annual_inflation_pct=annual_inflation_pct,
    )
    boost_monthly = monthly_saving + max(0.0, extra_daily_cut) * 30.0
    months_with_boost, _ = _months_to_reach_goal(
        target=target_price,
        already_saved=already_saved,
        monthly_deposit=boost_monthly,
        annual_return_pct=annual_return_pct,
        annual_inflation_pct=annual_inflation_pct,
    )

    months_saved: int | None = None
    if months_with_return is not None and months_with_boost is not None:
        months_saved = max(0, months_with_return - months_with_boost)

    progress = 0.0
    if target_price > 0:
        progress = min(100.0, max(0.0, (already_saved / target_price) * 100.0))

    return GoalForecast(
        item_name=item_name.strip() or "Goal",
        target_price=round(target_price, 2),
        already_saved=round(already_saved, 2),
        monthly_saving=round(monthly_saving, 2),
        annual_return_pct=annual_return_pct,
        annual_inflation_pct=annual_inflation_pct,
        months_plain=months_plain,
        months_with_return=months_with_return,
        months_with_boost=months_with_boost,
        months_saved_by_boost=months_saved,
        boost_monthly_saving=round(boost_monthly, 2),
        inflated_price_at_target=inflated_target,
        progress_pct=round(progress, 1),
    )


def future_value_sip(
    monthly_deposit: float,
    annual_return_pct: float,
    years: int,
    initial_amount: float = 0.0,
) -> float:
    """End-of-month compounding future value."""
    for name, val in (
        ("monthly_deposit", monthly_deposit),
        ("annual_return_pct", annual_return_pct),
        ("initial_amount", initial_amount),
    ):
        if not math.isfinite(val) or val < 0:
            raise ValueError(f"{name} must be a finite non-negative number")
    if not isinstance(years, int) or years < 1:
        raise ValueError("years must be a positive integer")
    months = years * 12
    r = (annual_return_pct / 100.0) / 12.0
    if r <= 0:
        return round(initial_amount + monthly_deposit * months, 2)
    fv_initial = initial_amount * ((1.0 + r) ** months)
    fv_sip = monthly_deposit * (((1.0 + r) ** months - 1.0) / r)
    return round(fv_initial + fv_sip, 2)


def forecast_wealth_comparison(
    monthly_saving: float,
    years: int = 5,
    initial_amount: float = 0.0,
    custom_sip_pct: float = 12.0,
) -> dict[str, Any]:
    """Compares Bank (3%), FD/RD (7%), Gold (10%), and Equity SIP (editable) with range."""
    for name, val in (
        ("monthly_saving", monthly_saving),
        ("initial_amount", initial_amount),
        ("custom_sip_pct", custom_sip_pct),
    ):
        if not math.isfinite(val) or val < 0:
            raise ValueError(f"{name} must be a finite non-negative number")
    if not isinstance(years, int) or years < 1:
        raise ValueError("years must be a positive integer")

    total_invested = round(initial_amount + monthly_saving * years * 12, 2)
    benchmarks = [
        {"name": "Bank Savings (Idle)", "rate_pct": 3.0},
        {"name": "FD / Recurring Deposit", "rate_pct": 7.0},
        {"name": "Gold / SGB (Assumed)", "rate_pct": 10.0},
        {"name": "Nifty 50 / SIP (Assumed)", "rate_pct": custom_sip_pct},
    ]

    results = []
    for b in benchmarks:
        base = future_value_sip(monthly_saving, b["rate_pct"], years, initial_amount)
        low = future_value_sip(
            monthly_saving, max(0.0, b["rate_pct"] - 2.0), years, initial_amount
        )
        high = future_value_sip(
            monthly_saving, b["rate_pct"] + 2.0, years, initial_amount
        )
        results.append(
            {
                "name": b["name"],
                "rate_pct": b["rate_pct"],
                "total_invested": total_invested,
                "projected_value": base,
                "low_estimate": low,
                "high_estimate": high,
                "gain": round(base - total_invested, 2),
            }
        )

    return {
        "years": years,
        "monthly_saving": round(monthly_saving, 2),
        "initial_amount": round(initial_amount, 2),
        "total_invested": total_invested,
        "benchmarks": results,
        "disclaimer": "Illustrative math based on assumed returns, not financial advice.",
    }


def _extract_valid_close(hist: Any) -> tuple[float, str | None] | None:
    if hist is None or getattr(hist, "empty", True) or "Close" not in hist:
        return None
    closes = hist["Close"].dropna()
    if closes.empty:
        return None
    for idx in range(len(closes) - 1, -1, -1):
        val = float(closes.iloc[idx])
        if math.isfinite(val) and val > 0:
            ts = closes.index[idx]
            ts_iso = ts.isoformat() if hasattr(ts, "isoformat") else str(ts)
            return val, ts_iso
    return None


def fetch_live_benchmarks(
    available_rupees: float = 10000.0,
    *,
    max_retries: int = 2,
    timeout_sec: float = 5.0,
) -> dict[str, Any]:
    """Fetches indicative NSE ETF prices via yfinance (free, no API key)."""
    if not math.isfinite(available_rupees) or available_rupees < 0:
        available_rupees = 0.0

    symbols = {
        "NIFTYBEES.NS": "Nifty 50 ETF (Nippon)",
        "GOLDBEES.NS": "Gold ETF (Nippon)",
    }
    quotes: list[dict[str, Any]] = []
    fetched_at = datetime.now(timezone.utc).isoformat()

    try:
        import yfinance as yf  # type: ignore
    except Exception as exc:
        logger.warning("yfinance import failed: %s", exc)
        return {
            "status": "unavailable",
            "fetched_at": fetched_at,
            "available_inr": round(available_rupees, 2),
            "quotes": [
                {
                    "symbol": sym,
                    "label": label,
                    "status": "unavailable",
                    "price_inr": None,
                    "indicative_units": None,
                    "quote_timestamp": None,
                    "error": "Market data client unavailable",
                }
                for sym, label in symbols.items()
            ],
            "disclaimer": "Market prices are indicative reference only, not stock advice.",
        }

    ok_count = 0
    for sym, label in symbols.items():
        quote_data: dict[str, Any] | None = None
        last_error: str | None = None
        for attempt in range(max_retries + 1):
            for period in ("5d", "1mo"):
                try:
                    hist = yf.Ticker(sym).history(period=period, timeout=timeout_sec)
                    extracted = _extract_valid_close(hist)
                    if extracted is not None:
                        price, ts_iso = extracted
                        units = math.floor(available_rupees / price)
                        quote_data = {
                            "symbol": sym,
                            "label": label,
                            "status": "ok",
                            "price_inr": round(price, 2),
                            "indicative_units": units,
                            "quote_timestamp": ts_iso,
                        }
                        break
                    last_error = "Market data unavailable"
                except Exception as exc:
                    last_error = f"{type(exc).__name__}: {exc}"
                    logger.warning(
                        "yfinance fetch failed for %s (period=%s, attempt=%d): %s",
                        sym,
                        period,
                        attempt + 1,
                        last_error,
                    )
            if quote_data is not None:
                break
            if attempt < max_retries:
                time.sleep(0.25 * (attempt + 1))

        if quote_data is not None:
            ok_count += 1
            quotes.append(quote_data)
        else:
            quotes.append(
                {
                    "symbol": sym,
                    "label": label,
                    "status": "unavailable",
                    "price_inr": None,
                    "indicative_units": None,
                    "quote_timestamp": None,
                    "error": last_error or "Market data unavailable",
                }
            )

    overall_status = (
        "ok"
        if ok_count == len(symbols)
        else ("partial" if ok_count > 0 else "unavailable")
    )
    return {
        "status": overall_status,
        "fetched_at": fetched_at,
        "available_inr": round(available_rupees, 2),
        "quotes": quotes,
        "disclaimer": "Market prices are indicative reference only, not stock advice.",
    }
