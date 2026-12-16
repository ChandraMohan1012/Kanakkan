"""Loads ONLY the authenticated user's real data from Supabase (RLS-isolated)."""

from __future__ import annotations

import os
from dataclasses import dataclass
from typing import Any

from dotenv import load_dotenv
from supabase import Client, create_client

load_dotenv()

DEFAULT_SUPABASE_URL = "https://zbrzdthuuxjvwkrhobvw.supabase.co"
DEFAULT_SUPABASE_ANON_KEY = "sb_publishable_nEDp87yicfRzTJHpfveMyQ_30Kj8eUl"


@dataclass
class RealUserSnapshot:
    user_id: str
    email: str
    accounts: list[dict[str, Any]]
    salary_cycles: list[dict[str, Any]]
    categories: list[dict[str, Any]]
    transactions: list[dict[str, Any]]
    payee_rules: list[dict[str, Any]]
    recurring_bills: list[dict[str, Any]]
    friend_loans: list[dict[str, Any]]
    feature_usage_daily: list[dict[str, Any]]
    capture_health: dict[str, Any] | None


def fetch_real_user_snapshot(
    email: str | None = None,
    password: str | None = None,
    supabase_url: str | None = None,
    supabase_key: str | None = None,
) -> RealUserSnapshot:
    url = supabase_url or os.getenv("SUPABASE_URL") or DEFAULT_SUPABASE_URL
    key = supabase_key or os.getenv("SUPABASE_ANON_KEY") or DEFAULT_SUPABASE_ANON_KEY
    user_email = (email or os.getenv("SUPABASE_EMAIL") or "").strip().lower()
    user_password = password or os.getenv("SUPABASE_PASSWORD") or ""

    if not user_email or not user_password:
        raise ValueError(
            "SUPABASE_EMAIL and SUPABASE_PASSWORD are required to load your real data."
        )

    client: Client = create_client(url, key)
    auth_res = client.auth.sign_in_with_password(
        {"email": user_email, "password": user_password}
    )
    user = auth_res.user
    if user is None:
        raise RuntimeError("Supabase sign-in failed.")

    uid = user.id
    accounts = (
        client.table("accounts")
        .select("*")
        .eq("user_id", uid)
        .eq("is_deleted", False)
        .execute()
        .data
        or []
    )
    cycles = (
        client.table("salary_cycles")
        .select("*")
        .eq("user_id", uid)
        .eq("is_deleted", False)
        .execute()
        .data
        or []
    )
    categories = (
        client.table("categories")
        .select("*")
        .eq("user_id", uid)
        .eq("is_deleted", False)
        .execute()
        .data
        or []
    )
    transactions = (
        client.table("transactions")
        .select("*")
        .eq("user_id", uid)
        .eq("is_deleted", False)
        .order("timestamp", desc=True)
        .execute()
        .data
        or []
    )

    def _safe_select(table: str, has_deleted: bool = True) -> list[dict[str, Any]]:
        try:
            q = client.table(table).select("*").eq("user_id", uid)
            if has_deleted:
                q = q.eq("is_deleted", False)
            return q.execute().data or []
        except Exception:
            return []

    payee_rules = _safe_select("payee_rules")
    recurring_bills = _safe_select("recurring_bills")
    friend_loans = _safe_select("friend_loans")
    feature_usage_daily = _safe_select("feature_usage_daily", has_deleted=False)
    health_rows = _safe_select("capture_health", has_deleted=False)
    capture_health = health_rows[0] if health_rows else None

    return RealUserSnapshot(
        user_id=uid,
        email=user_email,
        accounts=accounts,
        salary_cycles=cycles,
        categories=categories,
        transactions=transactions,
        payee_rules=payee_rules,
        recurring_bills=recurring_bills,
        friend_loans=friend_loans,
        feature_usage_daily=feature_usage_daily,
        capture_health=capture_health,
    )
