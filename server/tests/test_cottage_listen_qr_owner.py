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

"""QR 登录会话归属校验（CodeRabbit PR#7 server findings）。

- owner 记录缺失（Redis 重启 / TTL 过期）时必须拒绝领取 cookie，返回
  ``expired`` 让客户端重新生成二维码；
- owner 记录属于他人时用 ``error`` 状态拒绝——``forbidden`` 不在
  ``QrStatusResponse.status`` 的 Literal 里，会触发校验错误（HTTP 500）。
"""
from __future__ import annotations

import unittest
from types import SimpleNamespace
from unittest.mock import patch

from app.api.v1 import cottage_listen
from app.api.v1.cottage_listen import check_qr_status
from app.models.user import User, UserRole


class _FakeRedis:
    def __init__(self) -> None:
        self.store: dict[str, str] = {}

    def get(self, key: str):
        return self.store.get(key)

    def set(self, key: str, value, ex=None) -> bool:
        self.store[key] = str(value)
        return True

    def delete(self, key: str) -> int:
        return 1 if self.store.pop(key, None) is not None else 0


class QrOwnerBindingTests(unittest.TestCase):
    def setUp(self) -> None:
        self.redis = _FakeRedis()
        self.user = User(
            uid="qr-owner-uid",
            username="qr_owner",
            nickname="Owner",
            role=UserRole.partner_a,
            password_hash="x",
        )
        self.request = SimpleNamespace(headers={}, url=SimpleNamespace(scheme="http"), client=None)
        self.stored_cookies: list[tuple[str, str]] = []
        patches = [
            patch(
                "app.services.listen_together.netease_client.qr_check",
                return_value={"code": 803, "cookie": "MUSIC_U=session-secret; Max-Age=100"},
            ),
            patch(
                "app.services.listen_together.cookie_vault.set_cookie",
                side_effect=lambda redis_client, uid, cookie, ttl: self.stored_cookies.append((uid, cookie)),
            ),
            patch("app.services.listen_together.cookie_vault.set_login_ip"),
            patch("app.api.v1.cottage_listen._broadcast"),
        ]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)

    def _poll(self):
        return check_qr_status(request=self.request, key="unikey-1", current_user=self.user, redis_client=self.redis)

    def test_missing_owner_record_expires_session(self) -> None:
        # Redis 硬重启：绑定记录丢失但网易 key 仍有效，不得把 cookie 发给先轮询到的人。
        resp = self._poll()
        self.assertEqual(resp.status, "expired")
        self.assertEqual(self.stored_cookies, [])

    def test_foreign_owner_rejected_with_schema_valid_status(self) -> None:
        self.redis.store[cottage_listen._qr_owner_key("unikey-1")] = "some-other-uid"
        resp = self._poll()  # 旧实现会构造 status="forbidden" 并触发 pydantic ValidationError
        self.assertEqual(resp.status, "error")
        self.assertIn("不属于当前账号", resp.message or "")
        self.assertEqual(self.stored_cookies, [])

    def test_owner_can_claim_cookie(self) -> None:
        self.redis.store[cottage_listen._qr_owner_key("unikey-1")] = self.user.uid
        resp = self._poll()
        self.assertEqual(resp.status, "confirmed")
        self.assertEqual(self.stored_cookies, [(self.user.uid, "MUSIC_U=session-secret")])


if __name__ == "__main__":
    unittest.main()
