"""Trains Kanakkan CFO classifier strictly on real Supabase user data.

Zero mock or synthetic rows are used. Produces a ground-truth Verification
Scorecard (Actual vs Predicted) using Leave-One-Out CV (<30 samples) or
an 80/20 held-out test split (>=30 samples).
"""

from __future__ import annotations

import json
import re
from datetime import datetime
from pathlib import Path
from typing import Any

import joblib
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score
from sklearn.model_selection import LeaveOneOut, train_test_split
from sklearn.pipeline import Pipeline

from supabase_loader import RealUserSnapshot, fetch_real_user_snapshot

ARTIFACTS_DIR = Path(__file__).parent / "artifacts"


def get_user_artifact_paths(user_id: str) -> tuple[Path, Path]:
    safe_uid = re.sub(r"[^a-zA-Z0-9_-]", "", user_id)
    if not safe_uid:
        raise ValueError("Invalid user_id for artifact storage.")
    user_dir = ARTIFACTS_DIR / "users" / safe_uid
    user_dir.mkdir(parents=True, exist_ok=True)
    return (
        user_dir / "kanakkan_cfo_model.joblib",
        user_dir / "scorecard.json",
    )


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


def _make_pipeline() -> Pipeline:
    return Pipeline(
        [
            (
                "tfidf",
                TfidfVectorizer(
                    ngram_range=(1, 2),
                    min_df=1,
                    sublinear_tf=True,
                ),
            ),
            (
                "clf",
                LogisticRegression(
                    max_iter=500,
                    class_weight="balanced",
                    C=2.0,
                ),
            ),
        ]
    )


def train_and_verify(
    email: str | None = None,
    password: str | None = None,
) -> dict[str, Any]:
    ARTIFACTS_DIR.mkdir(parents=True, exist_ok=True)
    snapshot: RealUserSnapshot = fetch_real_user_snapshot(
        email=email, password=password
    )
    model_path, scorecard_path = get_user_artifact_paths(snapshot.user_id)

    tagged_debits = [
        t
        for t in snapshot.transactions
        if t.get("type") == "debit"
        and t.get("bucket")
        and not t.get("is_deleted", False)
    ]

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
            "trained_at": datetime.now().isoformat(),
        }
        scorecard_path.write_text(json.dumps(scorecard, indent=2), encoding="utf-8")
        return scorecard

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
            "trained_at": datetime.now().isoformat(),
        }
        scorecard_path.write_text(json.dumps(scorecard, indent=2), encoding="utf-8")
        return scorecard

    verification_rows: list[dict[str, Any]] = []
    eval_method: str

    if len(tagged_debits) < 30:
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
                conf = 1.0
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

    # Fit final production model on 100% of real tagged data
    final_model = _make_pipeline()
    final_model.fit(X, y)
    joblib.dump(final_model, model_path)

    scorecard = {
        "status": "trained",
        "evaluation_method": eval_method,
        "total_real_transactions": len(snapshot.transactions),
        "tagged_debits_count": len(tagged_debits),
        "classes": unique_classes,
        "accuracy_pct": round(acc * 100, 1),
        "matched_count": sum(1 for r in verification_rows if r["match"]),
        "tested_count": len(verification_rows),
        "rows": verification_rows,
        "trained_at": datetime.now().isoformat(),
    }
    scorecard_path.write_text(json.dumps(scorecard, indent=2), encoding="utf-8")
    return scorecard


if __name__ == "__main__":
    result = train_and_verify()
    print(json.dumps(result, indent=2))
