# Love Journal - a private journal + blog + real-time interaction platform for couples.
# Copyright (C) 2026 Love Journal Contributors
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published
# by the Free Software Foundation, version 3 of the License.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""Endpoint tests for the scheme of resolved cloud (NetEase) song URLs.

``GET /cottage/listen/songs/<id>/url`` used to upgrade NetEase's ``http://``
CDN link to ``https`` only when the *caller* reached the site over HTTPS. A
self-hosted HTTP deployment then handed iOS a cleartext link that App
Transport Security rejects outright for public domains: the room looked like
it was playing and nothing was audible. The upgrade is unconditional now.

The assertions run through the route rather than against ``_force_https``
alone, because the helper's body never changed — only the condition around
its call site did, and a unit test on the helper passes both before and after
the fix. ``TestClient`` defaults to ``http://testserver``, which is exactly
the deployment that used to break.
"""

from __future__ import annotations

import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.api.deps import get_current_user, get_optional_user, get_token, get_token_optional
from app.db.base import Base
from app.db.redis import get_redis
from app.db.session import get_db
from app.main import app
from app.models.site_setting import SiteSetting
from app.models.user import User, UserRole

_LISTEN = "app.api.v1.cottage_listen"
_CLOUD_SONG = "123456"


class ListenSongUrlSchemeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        Base.metadata.create_all(bind=cls.engine)
        cls.SessionLocal = sessionmaker(
            bind=cls.engine, autoflush=False, autocommit=False, class_=Session
        )

        db = cls.SessionLocal()
        try:
            partner = User(
                uid="uid-listen-scheme",
                username="listen_scheme",
                nickname="Listen Scheme",
                role=UserRole.partner_a,
                password_hash="x",
            )
            db.add(partner)
            db.add(SiteSetting(id=1, site_name="Test Site"))
            db.commit()
            db.refresh(partner)
            cls.partner_id = int(partner.id)
        finally:
            db.close()

        def _get_db_override():
            db = cls.SessionLocal()
            try:
                yield db
            finally:
                db.close()

        def _get_current_user_override():
            db = cls.SessionLocal()
            try:
                user = db.query(User).filter(User.id == cls.partner_id).first()
                if user is not None:
                    db.expunge(user)
                return user
            finally:
                db.close()

        app.dependency_overrides[get_db] = _get_db_override
        app.dependency_overrides[get_current_user] = _get_current_user_override
        app.dependency_overrides[get_optional_user] = _get_current_user_override
        app.dependency_overrides[get_token] = lambda: "test-token"
        app.dependency_overrides[get_token_optional] = lambda: "test-token"
        app.dependency_overrides[get_redis] = lambda: None

        cls.client = TestClient(app)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.client.close()
        app.dependency_overrides.clear()
        cls.engine.dispose()

    def _resolve(self, upstream_url: str | None, ttl_ms: int | None = None) -> dict:
        """Call the endpoint with a stubbed NetEase answer and a stored cookie."""
        payload = {"data": [{"url": upstream_url, "time": ttl_ms}]}
        with patch(f"{_LISTEN}.room.get_state", return_value={"current": {}}), patch(
            f"{_LISTEN}.cookie_vault.get_cookie", return_value="NMTID=fake"
        ), patch(f"{_LISTEN}.cookie_vault.get_login_ip", return_value=None), patch(
            f"{_LISTEN}.netease_client.song_url", return_value=payload
        ):
            resp = self.client.get(f"/v1/cottage/listen/songs/{_CLOUD_SONG}/url")
        self.assertEqual(resp.status_code, 200, msg=resp.text)
        return resp.json()

    def test_cleartext_cdn_link_is_upgraded_for_http_clients(self) -> None:
        # The regression: an http-scheme caller used to be handed NetEase's
        # http:// link verbatim, which iOS ATS blocks for public domains.
        body = self._resolve("http://m801.music.126.net/x.mp3?sign=abc")
        self.assertEqual(body["url"], "https://m801.music.126.net/x.mp3?sign=abc")
        self.assertEqual(body["provider"], "netease")
        self.assertIsNone(body["error_kind"])

    def test_signed_link_expiry_reaches_the_client(self) -> None:
        # iOS caches a resolve until this deadline (see `CachedSongUrl`), so the
        # backend has to report one whenever NetEase does — as *now + ttl*, in
        # milliseconds. Freezing the clock pins the reference point, the unit and
        # the direction: echoing the raw TTL, subtracting it, or using seconds all
        # fail here and would make the client re-resolve on the wrong schedule.
        now_ms = 1_700_000_000_000
        with patch(f"{_LISTEN}._now_ms", return_value=now_ms):
            body = self._resolve(
                "https://m801.music.126.net/x.mp3?sign=abc", ttl_ms=1_800_000
            )
        self.assertEqual(body["url"], "https://m801.music.126.net/x.mp3?sign=abc")
        self.assertEqual(body["expires_at_ms"], now_ms + 1_800_000)

        # No TTL from the upstream (local tracks) means no deadline is invented:
        # the client falls back to its own age cap.
        with patch(f"{_LISTEN}._now_ms", return_value=now_ms):
            body = self._resolve("https://m801.music.126.net/y.mp3")
        self.assertIsNone(body["expires_at_ms"])

    def test_unplayable_song_still_reports_no_url(self) -> None:
        body = self._resolve(None)
        self.assertIsNone(body["url"])
        self.assertEqual(body["error_kind"], "unavailable")


if __name__ == "__main__":
    unittest.main()
