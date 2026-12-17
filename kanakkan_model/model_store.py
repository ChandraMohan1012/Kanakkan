"""Private model storage. Cloud mode never loads unsigned local joblib files."""
import io
import json
import os
import re
import tempfile
import time
from pathlib import Path

import joblib
import sklearn
from cryptography.fernet import Fernet
from dotenv import load_dotenv
from supabase import create_client

load_dotenv()
BUCKET = "ai-models"
ROOT = Path(os.environ.get("CFO_ARTIFACTS_DIR") or Path(__file__).parent / "artifacts")
CACHE_SECONDS = 60


class StorageError(RuntimeError):
    pass


def cloud_enabled():
    mode = os.getenv("CFO_MODEL_STORAGE", "local")
    if mode not in {"local", "supabase"}:
        raise StorageError("Invalid CFO_MODEL_STORAGE")
    return mode == "supabase"


def _uid(uid):
    if not re.fullmatch(r"[a-zA-Z0-9_-]{1,128}", uid):
        raise StorageError("Invalid model owner")
    return uid


def _atomic(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
            tmp.close()
            os.replace(tmp.name, path)
        finally:
            tmp.close()
            Path(tmp.name).unlink(missing_ok=True)


def _storage():
    url = os.environ["SUPABASE_URL"]
    if not url.startswith("https://"):
        raise StorageError("Cloud storage requires HTTPS")
    return create_client(url, os.environ["CFO_STORAGE_SECRET_KEY"]).storage


def _bucket():
    storage = _storage()
    if storage.get_bucket(BUCKET).public is not False:
        raise StorageError("Model bucket must be private")
    return storage.from_(BUCKET)


def _cipher():
    return Fernet(os.environ["CFO_MODEL_KEY"].encode("ascii"))


def _cache(uid):
    return ROOT / "users" / uid / "current.enc"


def _object(uid):
    return f"users/{uid}/current.enc"


def _pack(uid, card, model):
    data = io.BytesIO()
    joblib.dump((uid, sklearn.__version__, card, model), data, compress=3)
    # Bind the authenticated owner before any deserialization.
    return _cipher().encrypt(uid.encode() + b"\0" + sklearn.__version__.encode() + b"\0" + data.getvalue())


def _unpack(uid, blob):
    owner, runtime, payload = _cipher().decrypt(blob).split(b"\0", 2)
    if owner != uid.encode() or runtime != sklearn.__version__.encode():
        raise StorageError("Model owner mismatch")
    saved_uid, version, card, model = joblib.load(io.BytesIO(payload))
    if saved_uid != uid or version != sklearn.__version__:
        raise StorageError("Model version mismatch. Retrain with the deployed dependencies.")
    if (card["status"] == "trained") != (model is not None):
        raise StorageError("Inconsistent model bundle")
    return card, model


def publish(uid, card, model=None):
    uid = _uid(uid)
    if not cloud_enabled():
        folder = ROOT / "users" / uid
        path = folder / "kanakkan_cfo_model.joblib"
        if model is None:
            path.unlink(missing_ok=True)
        else:
            data = io.BytesIO()
            joblib.dump(model, data)
            _atomic(path, data.getvalue())
        _atomic(folder / "scorecard.json", json.dumps(card, indent=2).encode())
        return
    try:
        blob = _pack(uid, card, model)
        _bucket().upload(_object(uid), blob, file_options={
            "content-type": "application/octet-stream", "cache-control": "0", "upsert": "true"
        })
        _atomic(_cache(uid), blob)
    except Exception as exc:
        raise StorageError("Cannot publish CFO model. Check private storage and keys.") from exc


def load(uid):
    uid = _uid(uid)
    if not cloud_enabled():
        folder = ROOT / "users" / uid
        card = folder / "scorecard.json"
        model = folder / "kanakkan_cfo_model.joblib"
        return (json.loads(card.read_text(encoding="utf-8")) if card.exists() else None,
                joblib.load(model) if model.exists() else None)
    try:
        path = _cache(uid)
        if path.exists() and 0 <= time.time() - path.stat().st_mtime < CACHE_SECONDS:
            try:
                return _unpack(uid, path.read_bytes())
            except Exception:
                pass  # Replace a damaged cache only with a verified download.
        bucket = _bucket()
        if not bucket.exists(_object(uid)):
            return None, None
        blob = bucket.download(_object(uid))
        result = _unpack(uid, blob)
        _atomic(path, blob)
        return result
    except Exception as exc:
        raise StorageError("Cannot retrieve a verified CFO model.") from exc


if __name__ == "__main__":
    if not cloud_enabled():
        raise SystemExit("Set CFO_MODEL_STORAGE=supabase first.")
    _cipher()
    storage = _storage()
    if not any(b.id == BUCKET for b in storage.list_buckets()):
        storage.create_bucket(BUCKET, options={"public": False})
    _bucket()
    print("Private ai-models bucket verified.")
