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
from app.api.v1.export import (
    _build_json_payload,
    _build_manifest,
    _import_data_json,
    _load_all_data,
)
from app.db.base import Base
from app.models import CottageMeetup, Notification  # noqa: F401 – registers tables
from app.models.user import User, UserRole
from app.schemas.auth import UpdatePreferencesRequest
from app.schemas.cottage_meetup import MeetupCreateRequest, MeetupUpdateRequest
from app.services import notification_delivery
from app.services.notification_delivery import (
    DELIVERY_STATUS_DELIVERED,
    DELIVERY_STATUS_PARTIAL,
    DELIVERY_STATUS_SUPPRESSED,
    NotificationDeliveryPayload,
    _persist_delivery_outcome,
    _persist_quiet_hours_status,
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

    def _notification_payload(self, recipient: User) -> NotificationDeliveryPayload:
        notification = Notification(
            recipient_id=recipient.id,
            type="chat.message",
            title="hi",
            body="hello",
            delivery_status=notification_delivery.DELIVERY_STATUS_PENDING,
        )
        self.db.add(notification)
        self.db.commit()
        self.db.refresh(notification)
        return NotificationDeliveryPayload(
            nid=notification.nid,
            recipient_id=recipient.id,
            type="chat.message",
            title="hi",
            body="hello",
            link=None,
            source_type="chat",
            source_id="m1",
        )

    def _status(self, nid: str) -> str:
        self.db.expire_all()
        return self.db.query(Notification).filter(Notification.nid == nid).one().delivery_status

    def test_quiet_hours_suppresses_external_delivery(self) -> None:
        self.b.timezone = "UTC"
        self.b.quiet_hours_start = "12:00"
        self.b.quiet_hours_end = "23:00"
        self.db.commit()
        payload = self._notification_payload(self.b)

        # Frozen at 15:00 UTC — inside 12:00–23:00 regardless of the wall clock.
        with patch("app.services.timezones.datetime", _FrozenDateTime):
            self.assertEqual(deliver_notification_payload(self.db, payload), DELIVERY_STATUS_SUPPRESSED)
            self.assertTrue(_persist_quiet_hours_status(payload.nid, DELIVERY_STATUS_SUPPRESSED, self.db))
        self.assertEqual(self._status(payload.nid), DELIVERY_STATUS_SUPPRESSED)
        # Terminal: the retry sweep must not pick the row up again.
        self.assertNotIn(DELIVERY_STATUS_SUPPRESSED, notification_delivery._RETRYABLE_DELIVERY_STATUSES)

        # Outside the window the same payload is delivered (no channels are
        # configured in tests, which counts as success).
        self.b.quiet_hours_start = "16:00"
        self.b.quiet_hours_end = "23:00"
        self.db.commit()
        with patch("app.services.timezones.datetime", _FrozenDateTime):
            self.assertEqual(deliver_notification_payload(self.db, payload), DELIVERY_STATUS_DELIVERED)
            self.assertFalse(in_quiet_hours(self.b))

    def test_quiet_hours_enabled_mid_delivery_is_partial(self) -> None:
        self.b.timezone = "UTC"
        self.b.quiet_hours_start = "16:00"
        self.b.quiet_hours_end = "23:00"
        self.db.commit()
        payload = self._notification_payload(self.b)
        # A second session commits the change while the email send is in flight;
        # the delivery session's cached user object still holds the old window.
        other = self.Session()

        def email_then_quiet(*_args, **_kwargs) -> None:
            row = other.query(User).filter(User.id == self.b.id).one()
            row.quiet_hours_start = "14:00"
            other.commit()

        try:
            with patch("app.services.timezones.datetime", _FrozenDateTime), patch.object(
                notification_delivery, "_deliver_email", side_effect=email_then_quiet
            ), patch.object(notification_delivery, "_deliver_web_push") as web_push:
                outcome = deliver_notification_payload(self.db, payload)
        finally:
            other.close()

        self.assertEqual(outcome, DELIVERY_STATUS_PARTIAL)
        web_push.assert_not_called()
        # Channels that already went out stay out; the row is not retried as a
        # whole and never reported as fully suppressed.
        self.assertTrue(_persist_quiet_hours_status(payload.nid, DELIVERY_STATUS_PARTIAL, self.db))
        self.assertEqual(self._status(payload.nid), DELIVERY_STATUS_PARTIAL)
        self.assertNotIn(DELIVERY_STATUS_PARTIAL, notification_delivery._RETRYABLE_DELIVERY_STATUSES)

    def test_quiet_hours_status_survives_a_dead_delivery_session(self) -> None:
        payload = self._notification_payload(self.b)
        broken = self.Session()
        broken.commit = lambda: (_ for _ in ()).throw(RuntimeError("session is gone"))  # type: ignore[method-assign]

        with patch.object(notification_delivery, "SessionLocal", self.Session):
            self.assertTrue(_persist_quiet_hours_status(payload.nid, DELIVERY_STATUS_SUPPRESSED, broken))

        broken.close()
        self.assertEqual(self._status(payload.nid), DELIVERY_STATUS_SUPPRESSED)

    def test_quiet_hours_status_reports_when_unpersistable(self) -> None:
        payload = self._notification_payload(self.b)
        broken = self.Session()
        broken.commit = lambda: (_ for _ in ()).throw(RuntimeError("session is gone"))  # type: ignore[method-assign]

        def unusable_session():
            raise RuntimeError("no connection either")

        with patch.object(notification_delivery, "SessionLocal", unusable_session):
            self.assertFalse(_persist_quiet_hours_status(payload.nid, DELIVERY_STATUS_SUPPRESSED, broken))

        broken.close()
        self.assertEqual(self._status(payload.nid), notification_delivery.DELIVERY_STATUS_PENDING)

    def test_quiet_hours_opening_without_any_send_is_suppressed(self) -> None:
        self.b.timezone = "UTC"
        self.b.quiet_hours_start = "16:00"
        self.b.quiet_hours_end = "23:00"
        self.db.commit()
        payload = self._notification_payload(self.b)
        other = self.Session()

        def email_skipped_then_window_opens(*_args, **_kwargs) -> bool:
            row = other.query(User).filter(User.id == self.b.id).one()
            row.quiet_hours_start = "14:00"
            other.commit()
            # chat.message never had an email to send, so nothing left the server.
            return False

        try:
            with patch("app.services.timezones.datetime", _FrozenDateTime), patch.object(
                notification_delivery, "_deliver_email", side_effect=email_skipped_then_window_opens
            ), patch.object(notification_delivery, "_deliver_web_push") as web_push:
                outcome = deliver_notification_payload(self.db, payload)
        finally:
            other.close()

        # Reporting "partial" here would claim an outbound send that never happened.
        self.assertEqual(outcome, DELIVERY_STATUS_SUPPRESSED)
        web_push.assert_not_called()

    def test_email_delivery_reports_only_real_sends(self) -> None:
        payload = NotificationDeliveryPayload(
            nid="nid-email",
            recipient_id=self.b.id,
            type="cottage_reminder.due",
            title="见面提醒",
            body="明天见",
            link=None,
            source_type="cottage_reminder",
            source_id="r1",
        )
        sent = []

        with patch.object(notification_delivery.settings, "notification_push_email_enabled", True), patch.object(
            notification_delivery.settings, "notification_push_email_partner_b", "bob@example.com"
        ), patch.object(notification_delivery.settings, "notification_smtp_host", ""):
            # An unconfigured relay sends nothing, so the caller must not treat the
            # notification as partially delivered when quiet hours begin.
            self.assertFalse(notification_delivery._deliver_email(self.b, payload))

        class _RecordingSMTP:
            def __init__(self, *_args, **_kwargs) -> None:
                pass

            def __enter__(self):
                return self

            def __exit__(self, *_exc):
                return False

            def starttls(self) -> None:
                pass

            def login(self, *_args) -> None:
                pass

            def send_message(self, message) -> None:
                sent.append(message)

        with patch.object(notification_delivery.settings, "notification_push_email_enabled", True), patch.object(
            notification_delivery.settings, "notification_push_email_partner_b", "bob@example.com"
        ), patch.object(
            notification_delivery.settings, "notification_smtp_host", "smtp.example.com"
        ), patch.object(
            notification_delivery.smtplib, "SMTP", _RecordingSMTP
        ):
            self.assertTrue(notification_delivery._deliver_email(self.b, payload))
            self.assertEqual(len(sent), 1)
            self.assertEqual(sent[0]["To"], "bob@example.com")

    def test_settled_notification_is_not_redelivered_from_a_stale_snapshot(self) -> None:
        payload = self._notification_payload(self.b)
        # The worker still holds the snapshot taken when the row was pending while
        # the scheduler has since suppressed it for the quiet-hours window.
        self.assertTrue(_persist_quiet_hours_status(payload.nid, DELIVERY_STATUS_SUPPRESSED, self.db))

        with patch.object(notification_delivery, "SessionLocal", self.Session), patch.object(
            notification_delivery, "_deliver_email"
        ) as email, patch.object(notification_delivery, "_deliver_web_push") as web_push, patch.object(
            notification_delivery, "_deliver_fcm_push"
        ) as fcm:
            notification_delivery.deliver_notification_payloads([payload])

        email.assert_not_called()
        web_push.assert_not_called()
        fcm.assert_not_called()
        self.assertEqual(self._status(payload.nid), DELIVERY_STATUS_SUPPRESSED)

    def test_later_failure_keeps_a_suppressed_notification_terminal(self) -> None:
        payload = self._notification_payload(self.b)
        self.assertTrue(_persist_quiet_hours_status(payload.nid, DELIVERY_STATUS_SUPPRESSED, self.db))

        # A channel error on a stale attempt must not make the row retryable again,
        # or it would go out the moment the recipient's window closes.
        _persist_delivery_outcome(self.db, payload, succeeded=False, error_message="device failed")

        self.assertEqual(self._status(payload.nid), DELIVERY_STATUS_SUPPRESSED)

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

    def test_concurrent_update_cannot_persist_an_inverted_window(self) -> None:
        from fastapi import HTTPException

        created = self._create(meet_at=_aware(2027, 1, 20, 10, 0), end_at=_aware(2027, 1, 21, 18, 0))
        # A partner's session that loaded the row before the other partner wrote
        # still carries version 1 and the old meet_at, exactly like a long-lived
        # request session would.
        stale = self.Session()
        loaded = stale.query(CottageMeetup).filter(CottageMeetup.rid == created.rid).one()
        self.assertEqual(loaded.version, 1)

        # Partner A moves the meetup later; the stored window stays valid.
        update_meetup(
            rid=created.rid,
            payload=MeetupUpdateRequest(meet_at=_aware(2027, 1, 21, 17, 0), version=1),
            db=self.db,
            current_user=self.a,
        )

        try:
            # Partner B shortens the trip against its stale read. Merged with the
            # cached meet_at the window looks fine, so only the version-guarded
            # write can keep the row from ending before it starts.
            with self.assertRaises(HTTPException) as ctx:
                update_meetup(
                    rid=created.rid,
                    payload=MeetupUpdateRequest(end_at=_aware(2027, 1, 20, 12, 0)),
                    db=stale,
                    current_user=self.b,
                )
        finally:
            stale.close()

        self.assertEqual(ctx.exception.status_code, 409)
        # The conflict message has to name the version the row actually holds: built
        # from the stale read it would say "current version 1", and a client acting on
        # it would retry with the version that just failed.
        self.assertIn("current version 2", ctx.exception.detail)
        self.assertIn("expected 1", ctx.exception.detail)
        self.db.expire_all()
        row = self.db.query(CottageMeetup).filter(CottageMeetup.rid == created.rid).one()
        self.assertEqual(row.version, 2)
        self.assertEqual(row.meet_at, _aware(2027, 1, 21, 17, 0))
        self.assertEqual(row.end_at, _aware(2027, 1, 21, 18, 0))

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

    def test_create_rejects_datetime_outside_utc_range(self) -> None:
        plus_one = timezone(timedelta(hours=1))
        # Normalizing to UTC would fall below datetime.min and fail at bind time.
        with self.assertRaises(ValidationError):
            MeetupCreateRequest(title="x", meet_at=datetime(1, 1, 1, 0, 30, tzinfo=plus_one))
        minus_one = timezone(timedelta(hours=-1))
        with self.assertRaises(ValidationError):
            MeetupCreateRequest(
                title="x",
                meet_at=_aware(2027, 5, 1, 10, 0),
                end_at=datetime(9999, 12, 31, 23, 30, tzinfo=minus_one),
            )
        same_instant = MeetupCreateRequest(
            title="x", meet_at=datetime(1, 1, 1, 1, 0, tzinfo=timezone.utc)
        )
        self.assertEqual(same_instant.meet_at.utcoffset(), timedelta(0))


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

    def test_restore_skips_meet_at_outside_utc_range(self) -> None:
        data = {
            "users": [],
            "cottage_meetups": [
                {
                    "rid": "33333333-3333-3333-3333-333333333333",
                    "creator_uid": self.a.uid,
                    "title": "越界的见面",
                    "meet_at": "0001-01-01T00:00:00+01:00",
                    "end_at": "0001-01-01T00:30:00+01:00",
                },
                {
                    "rid": "44444444-4444-4444-4444-444444444444",
                    "creator_uid": self.a.uid,
                    "title": "边界内的见面",
                    "meet_at": "0001-01-02T00:00:00+01:00",
                },
            ],
        }
        result = _import_data_json(self.db, data)
        self.db.commit()
        # The first record cannot be normalized to UTC; it is skipped instead of
        # rolling back the whole import.
        self.assertEqual(result["cottage_meetups"]["created"], 1)
        self.assertEqual(result["cottage_meetups"]["skipped"], 1)
        meetup = self.db.query(CottageMeetup).one()
        self.assertEqual(meetup.title, "边界内的见面")
        self.assertEqual(meetup.meet_at, _aware(1, 1, 1, 23, 0))

    def test_restore_drops_inverted_window_after_normalizing_offsets(self) -> None:
        data = {
            "users": [],
            "cottage_meetups": [
                {
                    "rid": "55555555-5555-5555-5555-555555555555",
                    "creator_uid": self.a.uid,
                    "title": "倒挂的见面",
                    # 2027-05-01T12:00Z is before meet_at once both are UTC.
                    "meet_at": "2027-05-02T10:00:00+00:00",
                    "end_at": "2027-05-01T20:00:00+08:00",
                },
                {
                    "rid": "66666666-6666-6666-6666-666666666666",
                    "creator_uid": self.a.uid,
                    "title": "跨时区的见面",
                    # 2027-05-02T02:00Z → 03:00Z is a valid window even though the
                    # wall-clock text looks reversed.
                    "meet_at": "2027-05-02T10:00:00+08:00",
                    "end_at": "2027-05-02T03:00:00+00:00",
                },
            ],
        }
        result = _import_data_json(self.db, data)
        self.db.commit()

        self.assertEqual(result["cottage_meetups"]["created"], 2)
        self.assertEqual(result["cottage_meetups"]["invalid_windows"], 1)
        rows = {row.title: row for row in self.db.query(CottageMeetup).all()}
        self.assertIsNone(rows["倒挂的见面"].end_at)
        self.assertEqual(rows["跨时区的见面"].end_at, _aware(2027, 5, 2, 3, 0))
        # A stored inversion would reject every later save, including a title edit.
        updated = update_meetup(
            rid=rows["倒挂的见面"].rid,
            payload=MeetupUpdateRequest(title="改名的见面", version=rows["倒挂的见面"].version),
            db=self.db,
            current_user=self.a,
        )
        self.assertEqual(updated.title, "改名的见面")

    def test_restore_keeps_archived_meetup_version(self) -> None:
        from fastapi import HTTPException

        data = {
            "users": [],
            "cottage_meetups": [
                {
                    "rid": "77777777-7777-7777-7777-777777777777",
                    "creator_uid": self.a.uid,
                    "title": "伴侣已保存的见面",
                    "meet_at": "2027-05-02T10:00:00+00:00",
                    "version": 7,
                },
                {
                    "rid": "88888888-8888-8888-8888-888888888888",
                    "creator_uid": self.a.uid,
                    "title": "旧格式归档的见面",
                    "meet_at": "2027-05-03T10:00:00+00:00",
                    "version": "not-a-number",
                },
                {
                    # ``json.loads("1e309")`` yields ``inf``; ``int(inf)`` overflows.
                    "rid": "99999999-9999-9999-9999-999999999999",
                    "creator_uid": self.a.uid,
                    "title": "无穷版本的见面",
                    "meet_at": "2027-05-04T10:00:00+00:00",
                    "version": float("inf"),
                },
                {
                    # Passes ``int()`` but cannot be bound to an Integer column.
                    "rid": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
                    "creator_uid": self.a.uid,
                    "title": "越界版本的见面",
                    "meet_at": "2027-05-05T10:00:00+00:00",
                    "version": 2**63,
                },
            ],
        }
        result = _import_data_json(self.db, data)
        self.db.commit()
        # One unusable version must not roll back the whole import.
        self.assertEqual(result["cottage_meetups"]["created"], 4)
        rows = {row.title: row for row in self.db.query(CottageMeetup).all()}
        self.assertEqual(rows["伴侣已保存的见面"].version, 7)
        # Archives written before the field existed, or carrying junk, fall back to 1.
        self.assertEqual(rows["旧格式归档的见面"].version, 1)
        self.assertEqual(rows["无穷版本的见面"].version, 1)
        self.assertEqual(rows["越界版本的见面"].version, 1)

        # A draft opened before the backup would overwrite the restored row outright
        # if the restore reset the counter back to 1.
        with self.assertRaises(HTTPException) as ctx:
            update_meetup(
                rid=rows["伴侣已保存的见面"].rid,
                payload=MeetupUpdateRequest(title="过期的草稿", version=1),
                db=self.db,
                current_user=self.b,
            )
        self.assertEqual(ctx.exception.status_code, 409)
        self.assertIn("current version 7", ctx.exception.detail)

        loaded = _load_all_data(self.db)
        payload = _build_json_payload(loaded, _build_manifest(loaded, "backup-meetups", self.a.uid))
        exported = {item["rid"]: item["version"] for item in payload["cottage_meetups"]}
        self.assertEqual(exported["77777777-7777-7777-7777-777777777777"], 7)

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
