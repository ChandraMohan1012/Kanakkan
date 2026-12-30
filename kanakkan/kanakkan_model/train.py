"""Trains Kanakkan CFO classifier strictly on real Supabase user data.

Zero mock or synthetic rows are used. Produces a ground-truth Verification
Scorecard (Actual vs Predicted) using Leave-One-Out CV (<30 samples) or
an 80/20 held-out test split (>=30 samples).
"""

from __future__ import annotations

from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import threading
from datetime import datetime, timezone
from typing import Any

import model_store
from model_store import StorageError, _parse_ts, load, publish
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score, classification_report
from sklearn.model_selection import LeaveOneOut, train_test_split
from sklearn.pipeline import FeatureUnion, Pipeline

from supabase_loader import RealUserSnapshot, fetch_real_user_snapshot

_LOCKS_GUARD = threading.Lock()
_USER_LOCKS: dict[str, threading.Lock] = {}


def _get_user_lock(user_id: str) -> threading.Lock:
    with _LOCKS_GUARD:
        lock = _USER_LOCKS.get(user_id)
        if lock is None:
            lock = threading.Lock()
            _USER_LOCKS[user_id] = lock
        return lock


_IS_WINDOWS = os.name == "nt"


@contextmanager
def _user_process_lock(user_id: str):
    lock_dir = Path(model_store.ROOT) / "locks"
    lock_dir.mkdir(parents=True, exist_ok=True)
    safe_id = "".join(c if c.isalnum() or c in "-_" else "_" for c in user_id)[:128]
    lock_path = lock_dir / f"{safe_id}.lock"
    with open(lock_path, "a+", encoding="utf-8") as fh:
        if _IS_WINDOWS:
            import msvcrt

            msvcrt.locking(fh.fileno(), msvcrt.LK_LOCK, 1)
            try:
                yield
            finally:
                fh.seek(0)
                msvcrt.locking(fh.fileno(), msvcrt.LK_UNLCK, 1)
        else:
            import fcntl

            fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
            try:
                yield
            finally:
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)


def build_feature_text(
    payee: str,
    amount_paise: int,
    timestamp_iso: str,
    upi_vpa: str | None = None,
) -> str:
    rupees = amount_paise / 100.0
    if rupees <= 50:
        band = "amt_micro"
    elif rupees <= 200:
        band = "amt_small"
    elif rupees <= 1000:
        band = "amt_medium"
    else:
        band = "amt_large"

    try:
        dt = datetime.fromisoformat(timestamp_iso.replace("Z", "+00:00"))
        hour = dt.hour
        day_type = "day_weekend" if dt.weekday() >= 5 else "day_weekday"
    except Exception:
        hour = 12
        day_type = "day_weekday"

    if 5 <= hour < 12:
        slot = "time_morning"
    elif 12 <= hour < 17:
        slot = "time_afternoon"
    elif 17 <= hour < 21:
        slot = "time_evening"
    else:
        slot = "time_night"

    vpa_part = (upi_vpa or "").replace("@", " ")
    return f"{payee} {vpa_part} {band} {slot} {day_type}".strip().lower()


MODEL_CONFIG_VERSION = "word_1_2_char_wb_3_5_balanced_logreg_alpha_0.5_v2"


def _is_balance_adjustment(t: dict[str, Any]) -> bool:
    note = str(t.get("note") or "")
    return (
        t.get("type") == "transfer"
        and t.get("source") == "sms"
        and t.get("payee") == "Bank Balance Sync"
        and (
            note.startswith("Auto-reconciled ")
            or note.startswith("bal-adj:v1:")
        )
    )


def _is_own_transfer(t: dict[str, Any]) -> bool:
    return t.get("payee") == "Own transfer" and str(t.get("note") or "").startswith("own-transfer:")


def _eligible_tagged_debits(transactions: list[dict[str, Any]]) -> list[dict[str, Any]]:
    eligible = [
        t
        for t in transactions
        if t.get("type") == "debit"
        and t.get("bucket")
        and not t.get("is_deleted", False)
        and not _is_balance_adjustment(t)
        and not _is_own_transfer(t)
    ]
    return sorted(eligible, key=_canonical_debit_tuple)


def _canonical_debit_tuple(t: dict[str, Any]) -> tuple[str, str, int, str, str, str]:
    return (
        str(t.get("id") or ""),
        str(t.get("payee") or ""),
        int(t.get("amount_paise") or 0),
        str(t.get("timestamp") or ""),
        str(t.get("upi_vpa") or ""),
        str(t.get("bucket") or ""),
    )


def compute_training_fingerprint(tagged_debits: list[dict[str, Any]]) -> str:
    rows = sorted(_canonical_debit_tuple(t) for t in tagged_debits)
    payload = {
        "model_config_version": MODEL_CONFIG_VERSION,
        "rows": rows,
    }
    encoded = json.dumps(
        payload, separators=(",", ":"), sort_keys=True, ensure_ascii=False
    ).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def _make_pipeline() -> Pipeline:
    return Pipeline(
        [
            (
                "features",
                # Fit both vocabularies inside each fold. Character fragments
                # retain evidence when merchant spellings or VPA suffixes vary.
                FeatureUnion([
                    ("word", TfidfVectorizer(ngram_range=(1, 2), sublinear_tf=True)),
                    ("char", TfidfVectorizer(analyzer="char_wb", ngram_range=(3, 5))),
                ]),
            ),
            (
                "clf",
                LogisticRegression(
                    max_iter=500,
                    class_weight="balanced",
                    alpha=0.5,
                ),
            ),
        ]
    )


def _is_reusable(
    card: dict[str, Any] | None,
    model: Any,
    fingerprint: str,
) -> bool:
    if not isinstance(card, dict):
        return False
    if card.get("training_fingerprint") != fingerprint:
        return False
    if card.get("model_config_version") != MODEL_CONFIG_VERSION:
        return False
    status = card.get("status")
    if status == "trained":
        return model is not None
    if status in {"insufficient_real_data", "single_class_only"}:
        return model is None
    return False


def ensure_model(
    email: str | None = None,
    password: str | None = None,
    bearer_token: str | None = None,
    force: bool = False,
) -> dict[str, Any]:
    snapshot: RealUserSnapshot = fetch_real_user_snapshot(
        email=email, password=password, bearer_token=bearer_token
    )
    snapshot_fetched_at = datetime.now(timezone.utc)
    with _get_user_lock(snapshot.user_id), _user_process_lock(snapshot.user_id):
        return _ensure_for_snapshot(
            snapshot, force=force, snapshot_fetched_at=snapshot_fetched_at
        )


def train_and_verify(
    email: str | None = None,
    password: str | None = None,
    bearer_token: str | None = None,
    force: bool = True,
) -> dict[str, Any]:
    return ensure_model(
        email=email,
        password=password,
        bearer_token=bearer_token,
        force=force,
    )


def _ensure_for_snapshot(
    snapshot: RealUserSnapshot,
    force: bool = False,
    snapshot_fetched_at: datetime | None = None,
) -> dict[str, Any]:
    tagged_debits = _eligible_tagged_debits(snapshot.transactions)
    fingerprint = compute_training_fingerprint(tagged_debits)
    card, model = load(snapshot.user_id)

    if card is not None and snapshot_fetched_at is not None:
        existing_ts = _parse_ts(card.get("trained_at"))
        if existing_ts is not None and existing_ts > snapshot_fetched_at:
            if not force:
                return {
                    **card,
                    "model_reused": True,
                    "model_action": "reused",
                }
            raise StorageError("Stale snapshot rejected: newer model already published.")

    if not force and _is_reusable(card, model, fingerprint):
        return {
            **card,
            "model_reused": True,
            "model_action": "reused",
            "total_real_transactions": len(snapshot.transactions),
        }

    return _train_for_snapshot(snapshot, fingerprint=fingerprint)


def _train_for_snapshot(
    snapshot: RealUserSnapshot,
    fingerprint: str | None = None,
) -> dict[str, Any]:
    tagged_debits = _eligible_tagged_debits(snapshot.transactions)
    if fingerprint is None:
        fingerprint = compute_training_fingerprint(tagged_debits)

    if len(tagged_debits) < 4:
        scorecard = {
            "status": "insufficient_real_data",
            "message": (
                f"Found {len(tagged_debits)} real tagged debit(s) in Supabase. "
                "Need at least 4 real tagged debits (2+ classes) to train & verify."
            ),
            "total_real_transactions": len(snapshot.transactions),
            "tagged_debits_count": len(tagged_debits),
            "accuracy_pct": None,
            "rows": [],
            "training_fingerprint": fingerprint,
            "model_config_version": MODEL_CONFIG_VERSION,
            "trained_at": datetime.now(timezone.utc).isoformat(),
        }
        publish(snapshot.user_id, scorecard)
        return {
            **scorecard,
            "model_reused": False,
            "model_action": "trained",
        }

    X = [
        build_feature_text(
            payee=t.get("payee", ""),
            amount_paise=int(t.get("amount_paise", 0)),
            timestamp_iso=str(t.get("timestamp", "")),
            upi_vpa=t.get("upi_vpa"),
        )
        for t in tagged_debits
    ]
    y = [str(t["bucket"]) for t in tagged_debits]
    unique_classes = sorted(set(y))

    if len(unique_classes) < 2:
        scorecard = {
            "status": "single_class_only",
            "message": (
                f"All {len(tagged_debits)} tagged debits have bucket '{unique_classes[0]}'. "
                "Tag at least 2 different buckets (e.g. Need & Want) to train classifier."
            ),
            "total_real_transactions": len(snapshot.transactions),
            "tagged_debits_count": len(tagged_debits),
            "accuracy_pct": None,
            "rows": [],
            "training_fingerprint": fingerprint,
            "model_config_version": MODEL_CONFIG_VERSION,
            "trained_at": datetime.now(timezone.utc).isoformat(),
        }
        publish(snapshot.user_id, scorecard)
        return {
            **scorecard,
            "model_reused": False,
            "model_action": "trained",
        }

    verification_rows: list[dict[str, Any]] = []
    eval_method: str

    class_counts = {c: y.count(c) for c in unique_classes}
    test_count = max(1, int(round(len(tagged_debits) * 0.2)))
    train_count = len(tagged_debits) - test_count
    can_stratify = (
        len(tagged_debits) >= 30
        and min(class_counts.values()) >= 2
        and test_count >= len(unique_classes)
        and train_count >= len(unique_classes)
    )
    limitations: list[str] = []
    singleton_classes = [c for c, cnt in class_counts.items() if cnt < 2]
    if singleton_classes:
        limitations.append(
            f"Singleton classes ({', '.join(singleton_classes)}) cannot be evaluated in held-out folds."
        )
    if len(tagged_debits) < 30:
        limitations.append("Small dataset (<30 tagged debits); metrics may vary with new transactions.")

    if not can_stratify:
        eval_method = "Leave-One-Out Cross-Validation (100% Real Data)"
        loo = LeaveOneOut()
        y_true_eval: list[str] = []
        y_pred_eval: list[str] = []

        for train_idx, test_idx in loo.split(X):
            X_tr = [X[i] for i in train_idx]
            y_tr = [y[i] for i in train_idx]
            idx = int(test_idx[0])
            txn = tagged_debits[idx]
            actual = y[idx]

            if len(set(y_tr)) < 2:
                pred = y_tr[0]
                conf = 0.0
            else:
                pipe = _make_pipeline()
                pipe.fit(X_tr, y_tr)
                pred = str(pipe.predict([X[idx]])[0])
                probs = pipe.predict_proba([X[idx]])[0]
                conf = float(max(probs))

            y_true_eval.append(actual)
            y_pred_eval.append(pred)
            verification_rows.append(
                {
                    "payee": txn.get("payee", ""),
                    "amount_inr": round(int(txn.get("amount_paise", 0)) / 100.0, 2),
                    "actual": actual,
                    "predicted": pred,
                    "confidence_pct": round(conf * 100, 1),
                    "match": actual == pred,
                }
            )
    else:
        eval_method = "80/20 Held-Out Test Split (100% Real Data)"
        indices = list(range(len(tagged_debits)))
        tr_idx, te_idx = train_test_split(
            indices, test_size=0.2, random_state=42, stratify=y
        )
        pipe = _make_pipeline()
        pipe.fit([X[i] for i in tr_idx], [y[i] for i in tr_idx])

        y_true_eval = []
        y_pred_eval = []
        for idx in te_idx:
            txn = tagged_debits[idx]
            actual = y[idx]
            pred = str(pipe.predict([X[idx]])[0])
            probs = pipe.predict_proba([X[idx]])[0]
            conf = float(max(probs))
            y_true_eval.append(actual)
            y_pred_eval.append(pred)
            verification_rows.append(
                {
                    "payee": txn.get("payee", ""),
                    "amount_inr": round(int(txn.get("amount_paise", 0)) / 100.0, 2),
                    "actual": actual,
                    "predicted": pred,
                    "confidence_pct": round(conf * 100, 1),
                    "match": actual == pred,
                }
            )

    acc = accuracy_score(y_true_eval, y_pred_eval)
    report = classification_report(
        y_true_eval, y_pred_eval, output_dict=True, zero_division=0
    )
    macro_f1 = float(report.get("macro avg", {}).get("f1-score", 0.0))

    # Fit final production model on 100% of real tagged data
    final_model = _make_pipeline()
    final_model.fit(X, y)

    scorecard = {
        "status": "trained",
        "evaluation_method": eval_method,
        "total_real_transactions": len(snapshot.transactions),
        "tagged_debits_count": len(tagged_debits),
        "classes": unique_classes,
        "class_counts": class_counts,
        "limitations": limitations,
        "accuracy_pct": round(acc * 100, 1),
        "macro_f1_pct": round(macro_f1 * 100, 1),
        "matched_count": sum(1 for r in verification_rows if r["match"]),
        "tested_count": len(verification_rows),
        "rows": verification_rows,
        "training_fingerprint": fingerprint,
        "model_config_version": MODEL_CONFIG_VERSION,
        "trained_at": datetime.now(timezone.utc).isoformat(),
    }
    publish(snapshot.user_id, scorecard, final_model)
    return {
        **scorecard,
        "model_reused": False,
        "model_action": "trained",
    }


if __name__ == "__main__":
    result = train_and_verify()
    print("Training status:", result["status"])
