"""Pure mathematical forecasting & compounding engine for Kanakkan CFO.

All formulas use consistent end-of-month monthly compounding and ceiling
month rounding. Calculations are illustrative math only, not financial advice.
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Any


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
        "total_invested": total_invested,
        "benchmarks": results,
        "disclaimer": "Illustrative math based on assumed returns, not financial advice.",
    }


def fetch_live_benchmarks(available_rupees: float = 10000.0) -> dict[str, Any]:
    """Fetches indicative NSE ETF prices via yfinance (free, no API key)."""
    symbols = {
        "NIFTYBEES.NS": "Nifty 50 ETF (Nippon)",
        "GOLDBEES.NS": "Gold ETF (Nippon)",
    }
    quotes: list[dict[str, Any]] = []
    try:
        import yfinance as yf  # type: ignore

        for sym, label in symbols.items():
            try:
                hist = yf.Ticker(sym).history(period="5d")
                if not hist.empty:
                    price = float(hist["Close"].iloc[-1])
                    units = math.floor(available_rupees / price) if price > 0 else 0
                    quotes.append(
                        {
                            "symbol": sym,
                            "label": label,
                            "price_inr": round(price, 2),
                            "indicative_units": units,
                        }
                    )
            except Exception:
                continue
    except Exception:
        pass

    return {
        "available_inr": round(available_rupees, 2),
        "quotes": quotes,
        "disclaimer": "Market prices are indicative reference only, not stock advice.",
    }
