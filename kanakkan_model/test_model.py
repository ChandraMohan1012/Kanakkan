"""Unit tests for Kanakkan CFO model storage, evaluation edge cases, and API bounds."""

from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from cryptography.fernet import Fernet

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


if __name__ == "__main__":
    unittest.main()
