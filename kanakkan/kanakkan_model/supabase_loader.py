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


def refresh_session(token: str):
    url = os.getenv("SUPABASE_URL") or DEFAULT_SUPABASE_URL
    key = os.getenv("SUPABASE_ANON_KEY") or DEFAULT_SUPABASE_ANON_KEY
    return create_client(url, key).auth.refresh_session(token).session


def authenticate_user(
    bearer_token: str | None = None,
    email: str | None = None,
    password: str | None = None,
    supabase_url: str | None = None,
    supabase_key: str | None = None,
) -> tuple[Client, str, str, str]:
    """Authenticates via Supabase JWT Bearer token or email/password.

    Returns `(client, user_id, user_email, access_token)` without querying tables.
    """
    url = supabase_url or os.getenv("SUPABASE_URL") or DEFAULT_SUPABASE_URL
    key = supabase_key or os.getenv("SUPABASE_ANON_KEY") or DEFAULT_SUPABASE_ANON_KEY
    client: Client = create_client(url, key)

    token = (bearer_token or "").strip()
    if token:
        try:
            user_res = client.auth.get_user(token)
        except Exception as exc:
            if str(getattr(exc, "status", "")) in {"401", "403"}:
                raise PermissionError("Session expired.") from exc
            raise
        user = getattr(user_res, "user", None)
        if user is None:
            raise PermissionError("Invalid or expired Supabase JWT token.")
        client.postgrest.auth(token)
        return client, user.id, (user.email or "").lower(), token

    user_email = (email or os.getenv("SUPABASE_EMAIL") or "").strip().lower()
    user_password = password or os.getenv("SUPABASE_PASSWORD") or ""
    if not user_email or not user_password:
        raise ValueError(
            "Supabase JWT token or email/password credentials are required."
        )

    auth_res = client.auth.sign_in_with_password(
        {"email": user_email, "password": user_password}
    )
    user = auth_res.user
    session = auth_res.session
    if user is None or session is None:
        raise RuntimeError("Supabase sign-in failed.")
    return client, user.id, (user.email or user_email).lower(), session.access_token


def fetch_real_user_snapshot(
    email: str | None = None,
    password: str | None = None,
    supabase_url: str | None = None,
    supabase_key: str | None = None,
    bearer_token: str | None = None,
) -> RealUserSnapshot:
    client, uid, user_email, _ = authenticate_user(
        bearer_token=bearer_token,
        email=email,
        password=password,
        supabase_url=supabase_url,
        supabase_key=supabase_key,
    )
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
