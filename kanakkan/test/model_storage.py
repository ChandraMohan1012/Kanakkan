"""Offline training-to-inference round trip. Never reads live storage."""
import os
import sys
import tempfile
from pathlib import Path
from unittest.mock import Mock, patch

from cryptography.fernet import Fernet

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "kanakkan_model"))
import model_store as store
import train

remote = {}
bucket = Mock()
bucket.upload.side_effect = lambda path, data, **kwargs: remote.update({path: data})
bucket.exists.side_effect = remote.__contains__
bucket.download.side_effect = remote.__getitem__
storage = Mock()
storage.get_bucket.return_value.public = False
storage.from_.return_value = bucket

with tempfile.TemporaryDirectory() as tmp, patch.object(store, "_storage", return_value=storage), patch.dict(
    os.environ, CFO_MODEL_STORAGE="supabase", CFO_MODEL_KEY=Fernet.generate_key().decode()
):
    store.ROOT = Path(tmp) / "runner"
    model = train._make_pipeline().fit(["test grocery", "test cinema"], ["need", "want"])
    card = {"status": "trained", "rows": [{"payee": "test grocery"}]}
    store.publish("alice", card, model)
    assert len(remote) == 1 and not list(store.ROOT.rglob("*.joblib"))
    assert b"test grocery" not in remote[store._object("alice")]
    store.ROOT = Path(tmp) / "instabox"
    restored, classifier = store.load("alice")
    assert restored == card and classifier.predict(["test cinema"])[0] == "want"
    store.load("alice")
    assert bucket.download.call_count == 1
    assert store.load("bob") == (None, None)

    for blob in (remote[store._object("alice")], b"corrupt"):
        remote[store._object("bob")] = blob
        with patch.object(store.joblib, "load", side_effect=AssertionError) as deserialize:
            try:
                store.load("bob")
            except store.StorageError:
                pass
            else:
                raise AssertionError("Invalid bundle accepted")
            deserialize.assert_not_called()

    store.ROOT = Path(tmp) / "runner"
    store.publish("alice", {"status": "insufficient_real_data"})
    store.ROOT = Path(tmp) / "instabox"
    os.utime(store._cache("alice"), (1,1))
    assert store.load("alice")[1] is None
    storage.get_bucket.return_value.public = True
    try:
        store.publish("alice", card, model)
    except store.StorageError:
        pass
    else:
        raise AssertionError("Public bucket accepted")

    os.environ["CFO_MODEL_STORAGE"] = "local"
    store.publish("alice", card, model)
    assert store.load("alice")[0] == card
    store.publish("alice", {"status": "insufficient_real_data"})
    assert store.load("alice")[1] is None
print("Model storage checks passed")
