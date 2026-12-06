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

"""推送注册加固（CodeRabbit PR#7 server findings）。

- 设备上限先剔除投递侧已停用的行再计数，否则全部 token 过期后账号会被 409 永久锁死；
- PostgreSQL 上用事务级 advisory lock 串行化「计数 + 插入」（SQLite 单写者，
  直接跳过，用桩会话断言方言分支，而不是假装 SQLite 能证明锁生效）；
- 畸形 endpoint（如 ``https://[``）返回 400 而不是 500，投递侧静默跳过。
"""
from __future__ import annotations

import unittest
from types import SimpleNamespace
from unittest.mock import patch

from fastapi import HTTPException
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.api.v1.push import _serialize_device_cap, upsert_fcm_token, upsert_push_subscription
from app.core.config import settings
from app.core.push_endpoint import (
    PushEndpointError,
    is_deliverable_web_push_endpoint,
    is_safe_web_push_endpoint,
    validate_web_push_endpoint,
)
from app.db.base import Base
from app.models.fcm_device_token import FcmDeviceToken
from app.models.push_subscription import PushSubscription
from app.models.user import User, UserRole
from app.schemas.push import FcmTokenUpsertRequest, PushSubscriptionKeys, PushSubscriptionUpsertRequest


class PushRegistrationTestBase(unittest.TestCase):
    def setUp(self) -> None:
        engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(bind=engine)
        self.db = sessionmaker(bind=engine)()
        self.user = User(
            uid="push-user-a", username="push_a", nickname="A",
            role=UserRole.partner_a, password_hash="x",
        )
        self.db.add(self.user)
        self.db.commit()
        self.addCleanup(self.db.close)

    def _subscription_payload(self, endpoint: str) -> PushSubscriptionUpsertRequest:
        return PushSubscriptionUpsertRequest(
            endpoint=endpoint,
            keys=PushSubscriptionKeys(p256dh="p-key", auth="a-key"),
        )


class DeviceCapPruningTests(PushRegistrationTestBase):
    def test_expired_fcm_tokens_pruned_before_cap(self) -> None:
        with patch.object(settings, "push_max_devices_per_user", 2):
            upsert_fcm_token(payload=FcmTokenUpsertRequest(token="old-1"), db=self.db, current_user=self.user)
            upsert_fcm_token(payload=FcmTokenUpsertRequest(token="old-2"), db=self.db, current_user=self.user)
            # 模拟投递侧把失效 token 置为 is_active=False（保留行）。
            self.db.query(FcmDeviceToken).update({FcmDeviceToken.is_active: False})
            self.db.commit()

            fresh = upsert_fcm_token(
                payload=FcmTokenUpsertRequest(token="brand-new"), db=self.db, current_user=self.user
            )
            self.assertTrue(fresh.is_active)
            # 旧行被剔除，新设备可以重新注册，表不会无限膨胀。
            self.assertEqual(self.db.query(FcmDeviceToken).count(), 1)

    def test_expired_subscriptions_pruned_before_cap(self) -> None:
        with patch.object(settings, "push_max_devices_per_user", 1):
            upsert_push_subscription(
                payload=self._subscription_payload("https://fcm.googleapis.com/fcm/send/stale"),
                db=self.db,
                current_user=self.user,
            )
            self.db.query(PushSubscription).update({PushSubscription.is_active: False})
            self.db.commit()
            upsert_push_subscription(
                payload=self._subscription_payload("https://fcm.googleapis.com/fcm/send/fresh"),
                db=self.db,
                current_user=self.user,
            )
            self.assertEqual(self.db.query(PushSubscription).count(), 1)

    def test_cap_still_enforced_for_usable_registrations(self) -> None:
        with patch.object(settings, "push_max_devices_per_user", 1):
            upsert_fcm_token(payload=FcmTokenUpsertRequest(token="live-1"), db=self.db, current_user=self.user)
            with self.assertRaises(HTTPException) as ctx:
                upsert_fcm_token(payload=FcmTokenUpsertRequest(token="live-2"), db=self.db, current_user=self.user)
            self.assertEqual(ctx.exception.status_code, 409)
            self.assertEqual(self.db.query(FcmDeviceToken).count(), 1)


class _RecordingSession:
    """Duck-typed stand-in for Session to assert the dialect guard."""

    def __init__(self, dialect_name: str) -> None:
        self._dialect_name = dialect_name
        self.executed: list[tuple[str, dict]] = []

    def get_bind(self):
        return SimpleNamespace(dialect=SimpleNamespace(name=self._dialect_name))

    def execute(self, stmt, params=None):
        self.executed.append((str(stmt), params or {}))


class DeviceCapSerializationTests(unittest.TestCase):
    def test_postgresql_acquires_transaction_advisory_lock(self) -> None:
        db = _RecordingSession("postgresql")
        _serialize_device_cap(db, FcmDeviceToken, 42)
        self.assertEqual(len(db.executed), 1)
        sql, params = db.executed[0]
        self.assertIn("pg_advisory_xact_lock", sql)
        # 锁键按表名 + 账号区分，覆盖两条注册路径的 计数→插入 窗口。
        self.assertEqual(params, {"lock_key": "fcm_device_tokens:42"})

    def test_sqlite_skips_advisory_lock(self) -> None:
        # SQLite（CI/测试库）是单写者，FOR UPDATE/锁是 no-op：这里断言的是
        # 方言守卫本身，而不是锁在 SQLite 上的“效果”。
        db = _RecordingSession("sqlite")
        _serialize_device_cap(db, PushSubscription, 7)
        self.assertEqual(db.executed, [])


class MalformedEndpointTests(PushRegistrationTestBase):
    def test_validate_translates_parse_error_to_policy_error(self) -> None:
        for endpoint in ("https://[", "https://]", "https://[::1"):
            with self.subTest(endpoint=endpoint):
                with self.assertRaises(PushEndpointError):
                    validate_web_push_endpoint(endpoint)
                self.assertFalse(is_safe_web_push_endpoint(endpoint))

    def test_registration_returns_400_not_500(self) -> None:
        with self.assertRaises(HTTPException) as ctx:
            upsert_push_subscription(
                payload=self._subscription_payload("https://["),
                db=self.db,
                current_user=self.user,
            )
        self.assertEqual(ctx.exception.status_code, 400)

    def test_delivery_check_skips_malformed_endpoint(self) -> None:
        # 旧订阅行里出现畸形 URL 时不得让投递循环整体崩溃。
        self.assertFalse(is_deliverable_web_push_endpoint("https://["))
        self.assertFalse(is_deliverable_web_push_endpoint("https://]"))
        self.assertFalse(is_deliverable_web_push_endpoint("https://[::1"))
        self.assertTrue(is_deliverable_web_push_endpoint("https://fcm.googleapis.com/fcm/send/ok"))


if __name__ == "__main__":
    unittest.main()
