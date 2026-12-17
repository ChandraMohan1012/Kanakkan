"""Offline CFO API contract checks. No live credentials or records."""
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "kanakkan_model"))
from fastapi.testclient import TestClient
import app

client = TestClient(app.app)
session = SimpleNamespace(access_token="new", refresh_token="rotated", expires_in=3600,
                          user=SimpleNamespace(id="a", email="test@example.com"))
with patch.object(app, "refresh_session", return_value=session) as refresh:
    result = client.post("/api/auth/refresh", json={"refresh_token": "old"})
    refresh.assert_called_once_with("old")
    assert result.status_code == 200 and result.json()["refresh_token"] == "rotated"
    assert result.headers["cache-control"] == "no-store"
with patch.object(app, "refresh_session", side_effect=ValueError("secret")):
    result = client.post("/api/auth/refresh", json={"refresh_token": "old"})
    assert result.status_code == 401 and "secret" not in result.text
with patch.object(app, "authenticate_user") as auth:
    auth.return_value = (auth, "a", "test@example.com", "new")
    auth.auth.get_session.return_value = session
    result = client.post("/api/auth/login", json={"email":"test@example.com","password":"fake"})
    assert result.status_code == 200 and result.json()["access_token"] == "new"
print("CFO session checks passed")
