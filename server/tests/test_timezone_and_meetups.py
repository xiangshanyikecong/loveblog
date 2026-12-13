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

"""Tests for the long-distance features: partner timezone / quiet hours and
the cottage meetup planner (见面倒计时 + 行程协作)."""
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from pydantic import ValidationError
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.api.v1.auth import update_my_preferences
from app.api.v1.cottage_chat import chat_state
from app.api.v1.cottage_meetups import (
    create_meetup,
    delete_meetup,
    list_meetups,
    update_meetup,
)
from app.api.v1.export import _import_data_json
from app.db.base import Base
from app.models import CottageMeetup, Notification  # noqa: F401 – registers tables
from app.models.user import User, UserRole
from app.schemas.auth import UpdatePreferencesRequest
from app.schemas.cottage_meetup import MeetupCreateRequest, MeetupUpdateRequest
from app.services.notification_delivery import (
    DELIVERY_STATUS_SUPPRESSED,
    NotificationDeliveryPayload,
    _persist_delivery_suppressed,
    deliver_notification_payload,
)
from app.services.timezones import in_quiet_hours, normalize_timezone


def _aware(*args, **kwargs) -> datetime:
    return datetime(*args, **kwargs, tzinfo=timezone.utc)


class _FrozenDateTime(datetime):
    """Freeze ``datetime.now`` inside app.services.timezones for tests."""

    FROZEN = _aware(2026, 12, 13, 15, 0)

    @classmethod
    def now(cls, tz=None):
        if tz is not None:
            return cls.FROZEN.astimezone(tz)
        return cls.FROZEN.replace(tzinfo=None)


class _DbTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self.engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(bind=self.engine)
        self.Session = sessionmaker(bind=self.engine)
        self.db = self.Session()
        self.a = self._partner("alice", UserRole.partner_a)
        self.b = self._partner("bob", UserRole.partner_b)

    def tearDown(self) -> None:
        self.db.close()
        self.engine.dispose()

    def _partner(self, username: str, role: UserRole) -> User:
        user = User(username=username, nickname=username, role=role, password_hash="hash")
        self.db.add(user)
        self.db.commit()
        self.db.refresh(user)
        return user


class TimezoneQuietHoursTests(_DbTestCase):
    def test_normalize_timezone(self) -> None:
        self.assertEqual(normalize_timezone(" Asia/Tokyo "), "Asia/Tokyo")
        self.assertIsNone(normalize_timezone(""))
        self.assertIsNone(normalize_timezone(None))
        with self.assertRaises(ValueError):
            normalize_timezone("Mars/Olympus_Mons")

    def test_quiet_hours_overnight_window(self) -> None:
        self.a.timezone = "Asia/Tokyo"
        self.a.quiet_hours_start = "22:30"
        self.a.quiet_hours_end = "08:00"
        # 23:30 Tokyo = 14:30 UTC
        in_window = _aware(2026, 12, 13, 14, 30)
        self.assertTrue(in_quiet_hours(self.a, in_window))
        # 07:59 Tokyo = 22:59 UTC (still quiet)
        self.assertTrue(in_quiet_hours(self.a, _aware(2026, 12, 12, 22, 59)))
        # 08:00 Tokyo = 23:00 UTC (quiet ends)
        self.assertFalse(in_quiet_hours(self.a, _aware(2026, 12, 12, 23, 0)))
        # 12:00 Tokyo = 03:00 UTC (awake)
        self.assertFalse(in_quiet_hours(self.a, _aware(2026, 12, 13, 3, 0)))

    def test_quiet_hours_disabled_without_timezone(self) -> None:
        self.a.quiet_hours_start = "00:00"
        self.a.quiet_hours_end = "23:59"
        self.assertFalse(in_quiet_hours(self.a, _aware(2026, 12, 13, 12, 0)))
        self.a.timezone = "Asia/Tokyo"
        self.assertTrue(in_quiet_hours(self.a, _aware(2026, 12, 13, 12, 0)))

    def test_preferences_request_validation(self) -> None:
        with self.assertRaises(ValidationError):
            UpdatePreferencesRequest(quiet_hours_start="22:00")
        with self.assertRaises(ValidationError):
            UpdatePreferencesRequest(quiet_hours_start="22:00", quiet_hours_end=None)
        with self.assertRaises(ValidationError):
            UpdatePreferencesRequest(
                timezone="Asia/Tokyo", quiet_hours_start="25:00", quiet_hours_end="07:00"
            )
        payload = UpdatePreferencesRequest(
            timezone="Asia/Tokyo", quiet_hours_start="23:00", quiet_hours_end="07:00"
        )
        self.assertEqual(payload.quiet_hours_start, "23:00")

    def test_update_preferences_endpoint(self) -> None:
        updated = update_my_preferences(
            payload=UpdatePreferencesRequest(
                timezone="America/New_York", quiet_hours_start="23:30", quiet_hours_end="07:30"
            ),
            db=self.db,
            current_user=self.a,
        )
        self.assertEqual(updated.timezone, "America/New_York")
        self.assertEqual(updated.quiet_hours_end, "07:30")
        # Sending only the timezone must not clear the window; sending both
        # cleared values clears it.
        cleared = update_my_preferences(
            payload=UpdatePreferencesRequest(quiet_hours_start="", quiet_hours_end=""),
            db=self.db,
            current_user=self.a,
        )
        self.assertIsNone(cleared.quiet_hours_start)
        self.assertIsNone(cleared.quiet_hours_end)
        self.assertEqual(cleared.timezone, "America/New_York")

    def test_chat_state_exposes_partner_timezone(self) -> None:
        self.b.timezone = "Europe/Berlin"
        self.b.quiet_hours_start = "23:00"
        self.b.quiet_hours_end = "07:00"
        self.db.commit()
        state = chat_state(db=self.db, current_user=self.a)
        self.assertEqual(state.partner_uid, self.b.uid)
        self.assertEqual(state.partner_timezone, "Europe/Berlin")
        self.assertEqual(state.partner_quiet_hours_start, "23:00")

    def test_quiet_hours_suppresses_external_delivery(self) -> None:
        self.b.timezone = "UTC"
        self.b.quiet_hours_start = "12:00"
        self.b.quiet_hours_end = "23:00"
        self.db.commit()
        notification = Notification(
            recipient_id=self.b.id,
            type="chat.message",
            title="hi",
            body="hello",
        )
        self.db.add(notification)
        self.db.commit()
        self.db.refresh(notification)

        payload = NotificationDeliveryPayload(
            nid=notification.nid,
            recipient_id=self.b.id,
            type="chat.message",
            title="hi",
            body="hello",
            link=None,
            source_type="chat",
            source_id="m1",
        )
        # Frozen at 15:00 UTC — inside 12:00–23:00 regardless of the wall clock.
        with patch("app.services.timezones.datetime", _FrozenDateTime):
            self.assertFalse(deliver_notification_payload(self.db, payload))
        _persist_delivery_suppressed(self.db, payload)
        self.db.refresh(notification)
        self.assertEqual(notification.delivery_status, DELIVERY_STATUS_SUPPRESSED)

        # Outside the window the same payload is delivered (no channels are
        # configured in tests, which counts as success).
        self.b.quiet_hours_start = "16:00"
        self.b.quiet_hours_end = "23:00"
        self.db.commit()
        with patch("app.services.timezones.datetime", _FrozenDateTime):
            self.assertTrue(deliver_notification_payload(self.db, payload))
            self.assertFalse(in_quiet_hours(self.b))

    def test_invalid_stored_quiet_hours_do_not_raise(self) -> None:
        self.b.timezone = "UTC"
        self.b.quiet_hours_start = "bad"
        self.b.quiet_hours_end = "08:00"
        with patch("app.services.timezones.datetime", _FrozenDateTime):
            self.assertFalse(in_quiet_hours(self.b))


class MeetupTests(_DbTestCase):
    def _create(self, user: User | None = None, **overrides):
        payload = MeetupCreateRequest(
            title=overrides.pop("title", "寒假见面"),
            location=overrides.pop("location", "上海虹桥"),
            meet_at=overrides.pop("meet_at", _aware(2027, 1, 20, 10, 0)),
            end_at=overrides.pop("end_at", None),
            note=overrides.pop("note", None),
            segments=overrides.pop(
                "segments",
                [
                    {
                        "mode": "flight",
                        "code": "MU5123",
                        "from_city": "北京",
                        "to_city": "上海",
                        "depart_at": _aware(2027, 1, 20, 7, 30),
                        "arrive_at": _aware(2027, 1, 20, 9, 45),
                    }
                ],
            ),
            linked_wish_ids=overrides.pop("linked_wish_ids", ["wid-1"]),
        )
        return create_meetup(
            payload=payload,
            db=self.db,
            current_user=user or self.a,
            idempotency_key=None,
        )

    def test_create_and_list_with_next(self) -> None:
        past = self._create(
            title="上次见面",
            meet_at=_aware(2026, 1, 1, 10, 0),
            segments=[],
            linked_wish_ids=[],
        )
        future = self._create()
        with patch(
            "app.api.v1.cottage_meetups._now",
            return_value=_aware(2026, 12, 13, 0, 0),
        ):
            listed = list_meetups(db=self.db, current_user=self.b)
        self.assertEqual([item.rid for item in listed.items], [past.rid, future.rid])
        self.assertIsNotNone(listed.next)
        self.assertEqual(listed.next.rid, future.rid)
        self.assertTrue(listed.items[0].is_past)
        self.assertFalse(listed.items[1].is_past)
        self.assertEqual(listed.items[1].segments[0].code, "MU5123")
        self.assertEqual(listed.items[1].linked_wish_ids, ["wid-1"])
        # SQLite stores naive datetimes; the response must still carry UTC so
        # the web client cannot misread it as local time.
        self.assertIsNotNone(listed.items[1].meet_at.tzinfo)
        # The partner (not the creator) sees the shared plan too.
        self.assertEqual(listed.items[1].creator_uid, self.a.uid)

    def test_update_and_delete(self) -> None:
        created = self._create()
        updated = update_meetup(
            rid=created.rid,
            payload=MeetupUpdateRequest(title="改签后的见面", meet_at=_aware(2027, 1, 21, 11, 0)),
            db=self.db,
            current_user=self.b,
        )
        self.assertEqual(updated.title, "改签后的见面")
        self.assertEqual(updated.version, 2)

        # end_at earlier than meet_at is rejected after merging with stored values.
        from fastapi import HTTPException

        with self.assertRaises(HTTPException) as ctx:
            update_meetup(
                rid=created.rid,
                payload=MeetupUpdateRequest(end_at=_aware(2027, 1, 20, 0, 0)),
                db=self.db,
                current_user=self.a,
            )
        self.assertEqual(ctx.exception.status_code, 422)

        delete_meetup(rid=created.rid, db=self.db, current_user=self.a)
        listed = list_meetups(db=self.db, current_user=self.b)
        self.assertEqual(listed.items, [])
        self.assertIsNone(listed.next)

    def test_validation_rejects_bad_times_and_modes(self) -> None:
        with self.assertRaises(ValidationError):
            MeetupCreateRequest(
                title="x",
                meet_at=datetime(2027, 1, 20, 10, 0),  # naive datetime
            )
        with self.assertRaises(ValidationError):
            MeetupCreateRequest(
                title="x",
                meet_at=_aware(2027, 1, 20, 10, 0),
                end_at=_aware(2027, 1, 19, 10, 0),
            )
        with self.assertRaises(ValidationError):
            MeetupCreateRequest(
                title="x",
                meet_at=_aware(2027, 1, 20, 10, 0),
                segments=[{"mode": "teleport", "code": "X1"}],
            )
        with self.assertRaises(ValidationError):
            MeetupCreateRequest(
                title="x",
                meet_at=_aware(2027, 1, 20, 10, 0),
                segments=[
                    {
                        "mode": "train",
                        "depart_at": _aware(2027, 1, 20, 12, 0),
                        "arrive_at": _aware(2027, 1, 20, 10, 0),
                    }
                ],
            )

    def test_idempotent_create_replays_same_row(self) -> None:
        payload = MeetupCreateRequest(title="第一次见面", meet_at=_aware(2027, 2, 1, 9, 0))
        first = create_meetup(
            payload=payload, db=self.db, current_user=self.a, idempotency_key="meetup-op-1"
        )
        second = create_meetup(
            payload=payload, db=self.db, current_user=self.a, idempotency_key="meetup-op-1"
        )
        self.assertEqual(first.rid, second.rid)
        self.assertEqual(
            self.db.query(CottageMeetup).filter(CottageMeetup.deleted_at.is_(None)).count(), 1
        )

    def test_idempotent_replay_after_delete_returns_conflict(self) -> None:
        payload = MeetupCreateRequest(title="会删掉的见面", meet_at=_aware(2027, 2, 2, 9, 0))
        created = create_meetup(
            payload=payload, db=self.db, current_user=self.a, idempotency_key="meetup-op-del"
        )
        delete_meetup(rid=created.rid, db=self.db, current_user=self.a)
        from fastapi import HTTPException

        with self.assertRaises(HTTPException) as ctx:
            create_meetup(
                payload=payload, db=self.db, current_user=self.a, idempotency_key="meetup-op-del"
            )
        self.assertEqual(ctx.exception.status_code, 409)

    def test_patch_rejects_explicit_null_for_required_fields(self) -> None:
        with self.assertRaises(ValidationError):
            MeetupUpdateRequest(title=None)
        with self.assertRaises(ValidationError):
            MeetupUpdateRequest(meet_at=None)
        # end_at can be explicitly cleared, and omitted fields stay untouched.
        cleared = MeetupUpdateRequest(end_at=None)
        self.assertIn("end_at", cleared.model_fields_set)

    def test_optimistic_version_conflict(self) -> None:
        created = self._create()
        from fastapi import HTTPException

        with self.assertRaises(HTTPException) as ctx:
            update_meetup(
                rid=created.rid,
                payload=MeetupUpdateRequest(title="过期编辑", version=created.version + 1),
                db=self.db,
                current_user=self.b,
            )
        self.assertEqual(ctx.exception.status_code, 409)

        updated = update_meetup(
            rid=created.rid,
            payload=MeetupUpdateRequest(title="正常编辑", version=created.version),
            db=self.db,
            current_user=self.b,
        )
        self.assertEqual(updated.version, created.version + 1)
        self.assertEqual(updated.title, "正常编辑")

    def test_aware_offset_is_stored_as_utc(self) -> None:
        # +08:00 input must round-trip as the same instant in UTC, not shift.
        created = create_meetup(
            payload=MeetupCreateRequest(
                title="时区存储",
                meet_at=datetime(2027, 3, 1, 10, 0, tzinfo=timezone(timedelta(hours=8))),
            ),
            db=self.db,
            current_user=self.a,
            idempotency_key=None,
        )
        fetched = (
            self.db.query(CottageMeetup).filter(CottageMeetup.rid == created.rid).one()
        )
        self.assertEqual(fetched.meet_at, _aware(2027, 3, 1, 2, 0))
        self.assertEqual(created.meet_at, _aware(2027, 3, 1, 2, 0))


class MeetupRestoreTests(_DbTestCase):
    def test_restore_validates_segments_and_keeps_valid_ones(self) -> None:
        data = {
            "users": [],
            "cottage_meetups": [
                {
                    "rid": "11111111-1111-1111-1111-111111111111",
                    "creator_uid": self.a.uid,
                    "title": "恢复的见面",
                    "meet_at": "2027-05-01T10:00:00+00:00",
                    "segments": [
                        {"mode": "flight", "code": "MU1"},
                        {"mode": "teleport"},
                        None,
                    ],
                    "linked_wish_ids": ["w1"],
                    "client_idempotency_key": "restore-key-1",
                }
            ],
        }
        result = _import_data_json(self.db, data)
        self.db.commit()
        self.assertEqual(result["cottage_meetups"]["created"], 1)
        self.assertEqual(result["cottage_meetups"]["invalid_segments"], 2)
        meetup = self.db.query(CottageMeetup).one()
        self.assertEqual(len(meetup.segments), 1)
        self.assertEqual(meetup.segments[0]["code"], "MU1")
        self.assertEqual(meetup.client_idempotency_key, "restore-key-1")
        # One bad segment must not poison the list endpoint.
        listed = list_meetups(db=self.db, current_user=self.a)
        self.assertEqual(len(listed.items), 1)

    def test_restore_drops_invalid_quiet_hours_and_timezone(self) -> None:
        data = {
            "users": [
                {
                    "uid": "22222222-2222-2222-2222-222222222222",
                    "username": "restored_b",
                    "nickname": "B",
                    "role": "PartnerB",
                    "timezone": "Mars/Olympus",
                    "quiet_hours_start": "bad",
                    "quiet_hours_end": "08:00",
                }
            ],
        }
        result = _import_data_json(self.db, data)
        self.db.commit()
        self.assertEqual(result["users"]["created"], 1)
        restored = (
            self.db.query(User)
            .filter(User.username == "restored_b")
            .one()
        )
        self.assertIsNone(restored.timezone)
        self.assertIsNone(restored.quiet_hours_start)
        self.assertIsNone(restored.quiet_hours_end)
