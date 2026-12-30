"""Unit tests for Kanakkan CFO model storage, evaluation edge cases, and API bounds."""

from __future__ import annotations

import math
import os
import sys
import tempfile
import threading
import types
import unittest
import warnings
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from cryptography.fernet import Fernet
from fastapi.testclient import TestClient

import app as cfo_app
import cfo_engine
import model_store
import train
from supabase_loader import RealUserSnapshot


class ModelLifecycleAndEvaluationTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self._orig_root = model_store.ROOT
        self._orig_storage = os.environ.get("CFO_MODEL_STORAGE")
        self._orig_key = os.environ.get("CFO_MODEL_KEY")
        model_store.ROOT = Path(self._tmp.name)
        os.environ["CFO_MODEL_STORAGE"] = "local"
        os.environ["CFO_MODEL_KEY"] = Fernet.generate_key().decode("ascii")

    def tearDown(self) -> None:
        model_store.ROOT = self._orig_root
        if self._orig_storage is None:
            os.environ.pop("CFO_MODEL_STORAGE", None)
        else:
            os.environ["CFO_MODEL_STORAGE"] = self._orig_storage
        if self._orig_key is None:
            os.environ.pop("CFO_MODEL_KEY", None)
        else:
            os.environ["CFO_MODEL_KEY"] = self._orig_key
        self._tmp.cleanup()

    def test_merchant_fragments_and_probabilities_survive_reload(self) -> None:
        texts = ["grocer01", "grocer02", "cinema01", "cinema02"]
        model = train._make_pipeline().fit(texts, ["need", "need", "want", "want"])
        unseen = ["grocer03", "cinema03"]
        self.assertEqual(model.predict(unseen).tolist(), ["need", "want"])
        uid = "fragment_test"
        card = {"status": "trained", "trained_at": "2026-12-18T12:00:00"}
        model_store.publish(uid, card, model)
        _, restored = model_store.load(uid)
        self.assertEqual(restored.classes_.tolist(), model.classes_.tolist())
        for row in restored.predict_proba(unseen):
            self.assertAlmostEqual(sum(row), 1.0)

    def test_stale_publish_rejected_and_delete_cleans_artifacts(self) -> None:
        uid = "user_test_1"
        newer = {"status": "insufficient_real_data", "trained_at": "2026-12-18T12:00:00"}
        older = {"status": "insufficient_real_data", "trained_at": "2026-12-18T11:00:00"}

        model_store.publish(uid, newer, None)
        with self.assertRaises(model_store.StorageError):
            model_store.publish(uid, older, None)

        self.assertTrue((model_store.ROOT / "users" / uid / "scorecard.json").exists())
        model_store.delete_user_artifacts(uid)
        self.assertFalse((model_store.ROOT / "users" / uid).exists())

    def test_fernet_pack_rejects_cross_user_unpack(self) -> None:
        blob = model_store._pack("user_a", {"status": "insufficient_real_data"}, None)
        with self.assertRaises(model_store.StorageError):
            model_store._unpack("user_b", blob)

    def test_small_dataset_and_many_classes_do_not_crash_stratified_split(self) -> None:
        # 30 samples across 7 classes -> 20% test_size is 6 (< 7 classes),
        # so train.py must safely fall back to Leave-One-Out without crashing.
        txns = []
        for i in range(30):
            txns.append(
                {
                    "type": "debit",
                    "bucket": f"bucket_{i % 7}",
                    "payee": f"Merchant {i % 7}",
                    "amount_paise": 10000 + i * 100,
                    "timestamp": "2026-12-18T10:00:00+05:30",
                    "is_deleted": False,
                }
            )
        snap = RealUserSnapshot(
            user_id="user_eval_1",
            email="test@example.com",
            accounts=[],
            salary_cycles=[],
            categories=[],
            transactions=txns,
            payee_rules=[],
            recurring_bills=[],
            friend_loans=[],
            feature_usage_daily=[],
            capture_health=None,
        )
        card = train._train_for_snapshot(snap)
        self.assertEqual(card["status"], "trained")
        self.assertIn("Leave-One-Out", card["evaluation_method"])

    def test_singleton_class_does_not_report_fake_full_confidence(self) -> None:
        # 4 samples: 3 'need', 1 'want' -> when 'want' is held out, only 1 class remains in train fold.
        txns = [
            {"type": "debit", "bucket": "need", "payee": "Bus", "amount_paise": 1000, "timestamp": "2026-12-18T09:00:00"},
            {"type": "debit", "bucket": "need", "payee": "Metro", "amount_paise": 2000, "timestamp": "2026-12-18T09:00:00"},
            {"type": "debit", "bucket": "need", "payee": "Auto", "amount_paise": 3000, "timestamp": "2026-12-18T09:00:00"},
            {"type": "debit", "bucket": "want", "payee": "Coffee", "amount_paise": 5000, "timestamp": "2026-12-18T16:00:00"},
        ]
        snap = RealUserSnapshot(
            user_id="user_eval_2",
            email="test@example.com",
            accounts=[],
            salary_cycles=[],
            categories=[],
            transactions=txns,
            payee_rules=[],
            recurring_bills=[],
            friend_loans=[],
            feature_usage_daily=[],
            capture_health=None,
        )
        card = train._train_for_snapshot(snap)
        self.assertEqual(card["status"], "trained")
        self.assertTrue(card["limitations"])
        want_row = [r for r in card["rows"] if r["actual"] == "want"][0]
        self.assertEqual(want_row["confidence_pct"], 0.0)


def _make_snapshot(user_id="user_reuse_1", txns=None, accounts=None):
    default_txns = [
        {"id": "t1", "type": "debit", "bucket": "need", "payee": "Bus", "amount_paise": 1000, "timestamp": "2026-12-18T09:00:00+05:30", "upi_vpa": "bus@upi", "is_deleted": False},
        {"id": "t2", "type": "debit", "bucket": "need", "payee": "Metro", "amount_paise": 2000, "timestamp": "2026-12-18T10:00:00+05:30", "upi_vpa": "metro@upi", "is_deleted": False},
        {"id": "t3", "type": "debit", "bucket": "want", "payee": "Coffee", "amount_paise": 5000, "timestamp": "2026-12-18T16:00:00+05:30", "upi_vpa": "cafe@upi", "is_deleted": False},
        {"id": "t4", "type": "debit", "bucket": "want", "payee": "Movie", "amount_paise": 25000, "timestamp": "2026-12-18T20:00:00+05:30", "upi_vpa": "pvr@upi", "is_deleted": False},
    ]
    return RealUserSnapshot(
        user_id=user_id,
        email="reuse@example.com",
        accounts=accounts if accounts is not None else [{"id": "a1", "balance_paise": 50000, "is_cash": False}],
        salary_cycles=[],
        categories=[],
        transactions=list(txns) if txns is not None else default_txns,
        payee_rules=[],
        recurring_bills=[],
        friend_loans=[],
        feature_usage_daily=[],
        capture_health=None,
    )


class ModelEnsureAndReuseTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self._orig_root = model_store.ROOT
        self._orig_storage = os.environ.get("CFO_MODEL_STORAGE")
        self._orig_key = os.environ.get("CFO_MODEL_KEY")
        model_store.ROOT = Path(self._tmp.name)
        os.environ["CFO_MODEL_STORAGE"] = "local"
        os.environ["CFO_MODEL_KEY"] = Fernet.generate_key().decode("ascii")

    def tearDown(self) -> None:
        model_store.ROOT = self._orig_root
        if self._orig_storage is None:
            os.environ.pop("CFO_MODEL_STORAGE", None)
        else:
            os.environ["CFO_MODEL_STORAGE"] = self._orig_storage
        if self._orig_key is None:
            os.environ.pop("CFO_MODEL_KEY", None)
        else:
            os.environ["CFO_MODEL_KEY"] = self._orig_key
        self._tmp.cleanup()

    def test_first_ensure_trains_once_and_repeat_reuses_without_deprecation_warning(self) -> None:
        snap = _make_snapshot()
        with warnings.catch_warnings(record=True) as caught:
            warnings.simplefilter("always", FutureWarning)
            with patch("train.fetch_real_user_snapshot", return_value=snap):
                first = train.ensure_model(bearer_token="tok")

        sklearn_deprecations = [
            w for w in caught
            if issubclass(w.category, FutureWarning) and "sklearn" in (w.filename or "")
        ]
        self.assertEqual(sklearn_deprecations, [])
        self.assertFalse(first["model_reused"])
        self.assertEqual(first["model_action"], "trained")
        self.assertEqual(first["status"], "trained")
        self.assertTrue(first["training_fingerprint"])
        trained_at = first["trained_at"]

        with patch("train.fetch_real_user_snapshot", return_value=snap), \
             patch("train._train_for_snapshot", side_effect=AssertionError("should not retrain")), \
             patch("train.publish", side_effect=AssertionError("should not republish")):
            second = train.ensure_model(bearer_token="tok")

        self.assertTrue(second["model_reused"])
        self.assertEqual(second["model_action"], "reused")
        self.assertEqual(second["trained_at"], trained_at)

    def test_reordered_and_unrelated_changes_reuse_while_training_changes_retrain(self) -> None:
        snap = _make_snapshot()
        with patch("train.fetch_real_user_snapshot", return_value=snap):
            first = train.ensure_model(bearer_token="tok")

        # Reorder transactions + add unrelated credit, untagged debit, balance adjustment, and account change
        reordered = list(reversed(snap.transactions)) + [
            {"id": "c1", "type": "credit", "bucket": None, "payee": "Salary", "amount_paise": 500000, "timestamp": "2026-12-19T09:00:00+05:30", "is_deleted": False},
            {"id": "u1", "type": "debit", "bucket": None, "payee": "Unknown", "amount_paise": 1000, "timestamp": "2026-12-19T10:00:00+05:30", "is_deleted": False},
            {"id": "adj1", "type": "transfer", "source": "sms", "bucket": None, "payee": "Bank Balance Sync", "note": "Auto-reconciled +₹75.90 drift", "amount_paise": 7590, "timestamp": "2026-12-19T10:05:00+05:30", "is_deleted": False},
        ]
        snap_unrelated = _make_snapshot(txns=reordered, accounts=[{"id": "a1", "balance_paise": 99999, "is_cash": False}])
        with patch("train.fetch_real_user_snapshot", return_value=snap_unrelated), \
             patch("train._train_for_snapshot", side_effect=AssertionError("should reuse")):
            reused = train.ensure_model(bearer_token="tok")
        self.assertTrue(reused["model_reused"])
        self.assertEqual(reused["trained_at"], first["trained_at"])

        # 1) New eligible debit -> retrains
        txns_added = list(snap.transactions) + [
            {"id": "t5", "type": "debit", "bucket": "need", "payee": "Auto", "amount_paise": 4000, "timestamp": "2026-12-19T11:00:00+05:30", "is_deleted": False},
        ]
        with patch("train.fetch_real_user_snapshot", return_value=_make_snapshot(txns=txns_added)):
            retrained_add = train.ensure_model(bearer_token="tok")
        self.assertFalse(retrained_add["model_reused"])

        # 2) Changed bucket -> retrains
        txns_bucket = [dict(t) for t in txns_added]
        txns_bucket[0]["bucket"] = "want"
        with patch("train.fetch_real_user_snapshot", return_value=_make_snapshot(txns=txns_bucket)):
            retrained_bucket = train.ensure_model(bearer_token="tok")
        self.assertFalse(retrained_bucket["model_reused"])

        # 3) Deleted eligible debit -> retrains
        txns_deleted = [dict(t) for t in txns_bucket]
        txns_deleted[-1]["is_deleted"] = True
        with patch("train.fetch_real_user_snapshot", return_value=_make_snapshot(txns=txns_deleted)):
            retrained_del = train.ensure_model(bearer_token="tok")
        self.assertFalse(retrained_del["model_reused"])

    def test_legacy_artifact_without_fingerprint_migrates_once(self) -> None:
        snap = _make_snapshot()
        legacy_card = {
            "status": "trained",
            "evaluation_method": "Leave-One-Out",
            "total_real_transactions": 4,
            "tagged_debits_count": 4,
            "accuracy_pct": 75.0,
            "rows": [],
            "trained_at": "2026-12-01T00:00:00+00:00",
        }
        model_store.publish(snap.user_id, legacy_card, train._make_pipeline().fit(["bus", "metro", "coffee", "movie"], ["need", "need", "want", "want"]))

        with patch("train.fetch_real_user_snapshot", return_value=snap):
            migrated = train.ensure_model(bearer_token="tok")
        self.assertFalse(migrated["model_reused"])
        self.assertTrue(migrated["training_fingerprint"])

        with patch("train.fetch_real_user_snapshot", return_value=snap), \
             patch("train._train_for_snapshot", side_effect=AssertionError("should reuse")):
            reused = train.ensure_model(bearer_token="tok")
        self.assertTrue(reused["model_reused"])

    def test_insufficient_and_single_class_states_reused_without_stale_predictor(self) -> None:
        # Insufficient data (<4)
        snap_small = _make_snapshot(user_id="user_small", txns=[
            {"id": "t1", "type": "debit", "bucket": "need", "payee": "Bus", "amount_paise": 1000, "timestamp": "2026-12-18T09:00:00+05:30"},
        ])
        with patch("train.fetch_real_user_snapshot", return_value=snap_small):
            r1 = train.ensure_model(bearer_token="tok")
        self.assertEqual(r1["status"], "insufficient_real_data")
        self.assertFalse(r1["model_reused"])
        _, loaded_model = model_store.load("user_small")
        self.assertIsNone(loaded_model)

        with patch("train.fetch_real_user_snapshot", return_value=snap_small), \
             patch("train._train_for_snapshot", side_effect=AssertionError("should reuse")):
            r2 = train.ensure_model(bearer_token="tok")
        self.assertTrue(r2["model_reused"])
        self.assertEqual(r2["status"], "insufficient_real_data")

        # Single class (>=4)
        snap_single = _make_snapshot(user_id="user_single", txns=[
            {"id": f"s{i}", "type": "debit", "bucket": "need", "payee": f"Bus {i}", "amount_paise": 1000, "timestamp": "2026-12-18T09:00:00+05:30"}
            for i in range(4)
        ])
        with patch("train.fetch_real_user_snapshot", return_value=snap_single):
            s1 = train.ensure_model(bearer_token="tok")
        self.assertEqual(s1["status"], "single_class_only")
        self.assertFalse(s1["model_reused"])
        _, loaded_single = model_store.load("user_single")
        self.assertIsNone(loaded_single)

        with patch("train.fetch_real_user_snapshot", return_value=snap_single), \
             patch("train._train_for_snapshot", side_effect=AssertionError("should reuse")):
            s2 = train.ensure_model(bearer_token="tok")
        self.assertTrue(s2["model_reused"])

    def test_storage_error_does_not_overwrite_existing_artifact_and_returns_503(self) -> None:
        snap = _make_snapshot(user_id="user_err")
        with patch("train.fetch_real_user_snapshot", return_value=snap):
            first = train.ensure_model(bearer_token="tok")

        client = TestClient(cfo_app.app)
        with patch("train.fetch_real_user_snapshot", return_value=snap), \
             patch("train.load", side_effect=model_store.StorageError("Cannot retrieve a verified CFO model.")), \
             patch("train.publish", side_effect=AssertionError("must not overwrite on storage error")):
            res = client.post("/api/model/ensure", headers={"Authorization": "Bearer tok"})
        self.assertEqual(res.status_code, 503)

        # Verify original artifact is still intact
        card, model = model_store.load("user_err")
        self.assertEqual(card["trained_at"], first["trained_at"])
        self.assertIsNotNone(model)

    def test_concurrent_ensure_trains_once_and_stale_snapshot_cannot_overwrite(self) -> None:
        snap = _make_snapshot(user_id="user_conc")
        train_calls = 0
        orig_train = train._train_for_snapshot

        def counting_train(*args, **kwargs):
            nonlocal train_calls
            train_calls += 1
            return orig_train(*args, **kwargs)

        results = []
        errors = []

        def worker():
            try:
                results.append(train.ensure_model(bearer_token="tok"))
            except Exception as exc:
                errors.append(exc)

        with patch("train.fetch_real_user_snapshot", return_value=snap), \
             patch("train._train_for_snapshot", side_effect=counting_train):
            t1 = threading.Thread(target=worker)
            t2 = threading.Thread(target=worker)
            t1.start()
            t2.start()
            t1.join()
            t2.join()

        self.assertEqual(errors, [])
        self.assertEqual(len(results), 2)
        self.assertEqual(train_calls, 1)
        self.assertEqual(sorted(r["model_reused"] for r in results), [False, True])

        # Stale snapshot fetched BEFORE newer model was published must not overwrite
        older_fetch = datetime.now(timezone.utc) - timedelta(minutes=5)
        txns_old = list(snap.transactions) + [
            {"id": "old_extra", "type": "debit", "bucket": "need", "payee": "Old", "amount_paise": 500, "timestamp": "2026-12-18T08:00:00+05:30"}
        ]
        stale_snap = _make_snapshot(user_id="user_conc", txns=txns_old)
        with patch("train.publish", side_effect=AssertionError("must not publish stale snapshot")):
            out = train._ensure_for_snapshot(stale_snap, force=False, snapshot_fetched_at=older_fetch)
        self.assertTrue(out["model_reused"])

    def test_api_ensure_train_and_predict_endpoints(self) -> None:
        snap = _make_snapshot(user_id="user_api")
        client = TestClient(cfo_app.app)
        with patch("train.fetch_real_user_snapshot", return_value=snap):
            r1 = client.post("/api/model/ensure", headers={"Authorization": "Bearer tok"})
            self.assertEqual(r1.status_code, 200)
            self.assertFalse(r1.json()["model_reused"])

            r2 = client.post("/api/model/ensure", headers={"Authorization": "Bearer tok"})
            self.assertEqual(r2.status_code, 200)
            self.assertTrue(r2.json()["model_reused"])

            # Intentional force-train still works
            r3 = client.post("/api/train", headers={"Authorization": "Bearer tok"})
            self.assertEqual(r3.status_code, 200)
            self.assertFalse(r3.json()["model_reused"])

        with patch("app.authenticate_user", return_value=(None, "user_api", "reuse@example.com", "tok")):
            pred = client.post(
                "/api/predict",
                headers={"Authorization": "Bearer tok"},
                json={"payee": "Bus", "amount_inr": 15, "hour": 9},
            )
        self.assertEqual(pred.status_code, 200)
        self.assertIn(pred.json()["predicted_bucket"], {"need", "want"})

    def test_process_lock_uses_temp_root_and_valid_fcntl_constants(self) -> None:
        with train._user_process_lock("user_lock_iso"):
            expected_lock = Path(model_store.ROOT) / "locks" / "user_lock_iso.lock"
            self.assertTrue(expected_lock.exists())

        calls = []
        fake_fcntl = types.SimpleNamespace(
            LOCK_EX=2,
            LOCK_UN=8,
            flock=lambda fd, op: calls.append(op),
        )
        with patch.object(train, "_IS_WINDOWS", False), \
             patch.dict(sys.modules, {"fcntl": fake_fcntl}):
            with train._user_process_lock("user_lock_posix"):
                pass
        self.assertEqual(calls, [2, 8])

    def test_predict_server_validation_and_recovery(self) -> None:
        snap = _make_snapshot(user_id="user_val_1")
        client = TestClient(cfo_app.app)
        with patch("train.fetch_real_user_snapshot", return_value=snap):
            r_init = client.post("/api/model/ensure", headers={"Authorization": "Bearer tok"})
            self.assertEqual(r_init.status_code, 200)

        with patch("app.authenticate_user", return_value=(None, "user_val_1", "reuse@example.com", "tok")):
            # Invalid amounts: negative, zero, missing, non-finite
            for bad_amt in (-100, 0, None, "NaN", "Infinity"):
                payload = {"payee": "Kailash", "hour": 16}
                if bad_amt is not None:
                    payload["amount_inr"] = bad_amt
                res = client.post("/api/predict", headers={"Authorization": "Bearer tok"}, json=payload)
                self.assertEqual(res.status_code, 422, f"Expected 422 for amount={bad_amt}")
                self.assertNotIn("predicted_bucket", res.json())

            # Invalid hours: -1, 24, 25, fractional, null
            for bad_hr in (-1, 24, 25, 12.5, None):
                res = client.post(
                    "/api/predict",
                    headers={"Authorization": "Bearer tok"},
                    json={"payee": "Kailash", "amount_inr": 100, "hour": bad_hr},
                )
                self.assertEqual(res.status_code, 422, f"Expected 422 for hour={bad_hr}")
                self.assertNotIn("predicted_bucket", res.json())

            # Invalid payees: empty, whitespace-only, missing
            for bad_payee in ("", "   ", None):
                payload = {"amount_inr": 100, "hour": 16}
                if bad_payee is not None:
                    payload["payee"] = bad_payee
                res = client.post("/api/predict", headers={"Authorization": "Bearer tok"}, json=payload)
                self.assertEqual(res.status_code, 422, f"Expected 422 for payee={bad_payee!r}")
                self.assertNotIn("predicted_bucket", res.json())

            # Valid boundary hours (0 and 23) and recovery after errors
            for ok_hr in (0, 23):
                res = client.post(
                    "/api/predict",
                    headers={"Authorization": "Bearer tok"},
                    json={"payee": "Bus", "amount_inr": 20, "hour": ok_hr},
                )
                self.assertEqual(res.status_code, 200)
                self.assertIn(res.json()["predicted_bucket"], {"need", "want"})


class WealthAndEtfForecastTests(unittest.TestCase):
    def test_zero_return_lump_sum_and_sip_exact_math(self) -> None:
        res = cfo_engine.forecast_wealth_comparison(
            monthly_saving=2500,
            years=5,
            initial_amount=10000,
            custom_sip_pct=0.0,
        )
        self.assertEqual(res["total_invested"], 160000.0)
        custom = [b for b in res["benchmarks"] if "Nifty" in b["name"]][0]
        self.assertEqual(custom["projected_value"], 160000.0)
        self.assertEqual(custom["gain"], 0.0)

        # Positive benchmarks also include initial_amount
        for b in res["benchmarks"]:
            self.assertEqual(b["total_invested"], 160000.0)
            if b["rate_pct"] > 0:
                self.assertGreater(b["projected_value"], 160000.0)
                self.assertEqual(
                    b["gain"], round(b["projected_value"] - 160000.0, 2)
                )

    def test_invalid_wealth_inputs_rejected(self) -> None:
        for kwargs in (
            {"monthly_saving": -100, "years": 5, "initial_amount": 0},
            {"monthly_saving": 1000, "years": 0, "initial_amount": 0},
            {"monthly_saving": 1000, "years": 5, "initial_amount": -1},
            {"monthly_saving": math.nan, "years": 5, "initial_amount": 0},
            {"monthly_saving": 1000, "years": 5, "initial_amount": math.inf},
        ):
            with self.assertRaises(ValueError):
                cfo_engine.forecast_wealth_comparison(**kwargs)

    def test_fetch_live_benchmarks_handles_trailing_nan_and_failures(self) -> None:
        class _FakeSeries:
            def __init__(self, values, index):
                self._values = values
                self.index = index

            @property
            def empty(self):
                return len(self._values) == 0

            def dropna(self):
                pairs = [
                    (v, i)
                    for v, i in zip(self._values, self.index)
                    if v is not None and not (isinstance(v, float) and math.isnan(v))
                ]
                return _FakeSeries([p[0] for p in pairs], [p[1] for p in pairs])

            @property
            def iloc(self):
                return self

            def __getitem__(self, idx):
                return self._values[idx]

            def __len__(self):
                return len(self._values)

        class _FakeDf:
            def __init__(self, closes, index):
                self._closes = closes
                self._index = index

            @property
            def empty(self):
                return len(self._closes) == 0

            def __contains__(self, key):
                return key == "Close"

            def __getitem__(self, key):
                return _FakeSeries(self._closes, self._index)

        class _FakeTicker:
            def __init__(self, sym):
                self.sym = sym

            def history(self, period="5d", timeout=5.0):
                if self.sym == "NIFTYBEES.NS":
                    # Trailing NaN when market is closed; must use 250.0
                    return _FakeDf([250.0, float("nan")], ["2026-12-18", "2026-12-20"])
                raise RuntimeError("network timeout")

        fake_yf = types.SimpleNamespace(Ticker=_FakeTicker)
        with patch.dict(sys.modules, {"yfinance": fake_yf}):
            out = cfo_engine.fetch_live_benchmarks(available_rupees=1000.0, max_retries=1)

        self.assertEqual(out["status"], "partial")
        nifty, gold = out["quotes"]
        self.assertEqual(nifty["status"], "ok")
        self.assertEqual(nifty["price_inr"], 250.0)
        self.assertEqual(nifty["indicative_units"], 4)
        self.assertEqual(nifty["quote_timestamp"], "2026-12-18")
        self.assertEqual(gold["status"], "unavailable")
        self.assertIsNone(gold["price_inr"])
        self.assertIsNone(gold["indicative_units"])

    def test_wealth_endpoint_and_frontend_payload(self) -> None:
        client = TestClient(cfo_app.app)
        with patch.object(
            cfo_app,
            "fetch_live_benchmarks",
            return_value={
                "status": "unavailable",
                "fetched_at": "2026-12-20T00:00:00+00:00",
                "available_inr": 10000.0,
                "quotes": [],
                "disclaimer": "Indicative only.",
            },
        ):
            res = client.post(
                "/api/forecast/wealth",
                json={
                    "monthly_saving": 2500,
                    "years": 5,
                    "initial_amount": 10000,
                    "custom_sip_pct": 0.0,
                    "available_for_units": 10000,
                },
            )
            self.assertEqual(res.status_code, 200)
            data = res.json()
            self.assertEqual(data["wealth"]["total_invested"], 160000.0)
            custom = [b for b in data["wealth"]["benchmarks"] if "Nifty" in b["name"]][0]
            self.assertEqual(custom["projected_value"], 160000.0)
            self.assertEqual(custom["gain"], 0.0)

            bad = client.post(
                "/api/forecast/wealth",
                json={"monthly_saving": -1, "years": 5, "initial_amount": 10000},
            )
            self.assertEqual(bad.status_code, 422)

        html = client.get("/").text
        self.assertIn("initial_amount: lumpSum", html)
        self.assertIn("Market data unavailable", html)


if __name__ == "__main__":
    unittest.main()
