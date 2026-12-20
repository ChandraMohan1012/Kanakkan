"""Unit tests for Kanakkan CFO model storage, evaluation edge cases, and API bounds."""

from __future__ import annotations

import math
import os
import sys
import tempfile
import types
import unittest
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
