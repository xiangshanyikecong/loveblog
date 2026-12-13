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

"""Best-effort external delivery for in-app notifications."""
from __future__ import annotations

import json
import logging
import queue
import smtplib
import threading
from dataclasses import dataclass
from datetime import datetime, timezone
from email.message import EmailMessage

from sqlalchemy import event, update
from sqlalchemy.orm import Session

from app.db.session import SessionLocal

from app.core.config import settings
from app.core.push_endpoint import is_deliverable_web_push_endpoint
from app.models.fcm_device_token import FcmDeviceToken
from app.models.push_subscription import PushSubscription
from app.models.notification import Notification
from app.models.user import User, UserRole
from app.services.timezones import in_quiet_hours

try:
    from pywebpush import WebPushException, webpush
except ImportError:  # pragma: no cover - covered indirectly once dependency is installed
    WebPushException = Exception
    webpush = None

try:
    import firebase_admin
    from firebase_admin import credentials, messaging
except ImportError:  # pragma: no cover - optional deployment dependency
    firebase_admin = None
    credentials = None
    messaging = None


logger = logging.getLogger(__name__)

_SCHEDULED_TYPES = frozenset(
    {
        "event.reminder",
        "cottage_reminder.due",
        "capsule.open",
    }
)
_PENDING_NOTIFICATION_OBJECTS_KEY = "pending_notification_objects"
_PENDING_NOTIFICATION_PAYLOADS_KEY = "pending_notification_payloads"
_PENDING_NOTIFICATION_PREPARED_KEY = "pending_notification_prepared"
DELIVERY_STATUS_NOT_QUEUED = "not_queued"
DELIVERY_STATUS_PENDING = "pending"
DELIVERY_STATUS_DELIVERED = "delivered"
DELIVERY_STATUS_FAILED = "failed"
# Push/email skipped because the recipient is inside their quiet-hours window.
# Unlike "failed" this is terminal: the scheduler never retries it, and the
# in-app notification row stays unread so nothing is lost.
DELIVERY_STATUS_SUPPRESSED = "suppressed"
# Channels that had already gone out when the quiet-hours window opened: the
# skipped channels stay skipped, the notification is not retried as a whole.
DELIVERY_STATUS_PARTIAL = "partial"
_RETRYABLE_DELIVERY_STATUSES = frozenset({DELIVERY_STATUS_PENDING, DELIVERY_STATUS_FAILED})
_QUIET_HOURS_STATUSES = (DELIVERY_STATUS_SUPPRESSED, DELIVERY_STATUS_PARTIAL)
# Statuses no later pass may act on. Queue snapshots and retry sweeps race with
# the scheduler, so every delivery entry point re-reads the row before sending.
_TERMINAL_DELIVERY_STATUSES = frozenset(
    {DELIVERY_STATUS_DELIVERED} | set(_QUIET_HOURS_STATUSES)
)
_QUIET_HOURS_WRITE_ATTEMPTS = 3
_MAX_DELIVERY_ERROR_LENGTH = 500
_FCM_APP_NAME = "love-node-fcm"
_FCM_APP = None


@dataclass(slots=True)
class NotificationDeliveryPayload:
    nid: str | None
    recipient_id: int
    type: str
    title: str
    body: str | None
    link: str | None
    source_type: str | None
    source_id: str | None

    def to_push_data(self) -> dict[str, str | None]:
        return {
            "nid": self.nid,
            "type": self.type,
            "title": self.title,
            "body": self.body,
            "link": self.link,
            "source_type": self.source_type,
            "source_id": self.source_id,
        }


def queue_notification_delivery(db: Session, notification: Notification) -> None:
    notification.delivery_status = DELIVERY_STATUS_PENDING
    notification.delivery_last_error = None
    notification.delivery_completed_at = None
    pending: list[Notification] = db.info.setdefault(_PENDING_NOTIFICATION_OBJECTS_KEY, [])
    if notification not in pending:
        pending.append(notification)


def _snapshot_notification(notification: Notification) -> NotificationDeliveryPayload:
    return NotificationDeliveryPayload(
        nid=notification.nid,
        recipient_id=notification.recipient_id,
        type=notification.type,
        title=notification.title,
        body=notification.body,
        link=notification.link,
        source_type=notification.source_type,
        source_id=notification.source_id,
    )


def _clear_session_delivery_state(session: Session) -> None:
    session.info.pop(_PENDING_NOTIFICATION_OBJECTS_KEY, None)
    session.info.pop(_PENDING_NOTIFICATION_PAYLOADS_KEY, None)
    session.info.pop(_PENDING_NOTIFICATION_PREPARED_KEY, None)


def _normalized_delivery_error(error_message: str | None) -> str | None:
    if error_message is None:
        return None
    normalized = error_message.strip()
    if not normalized:
        return None
    return normalized[:_MAX_DELIVERY_ERROR_LENGTH]


def _mark_delivery_outcome(
    notification: Notification,
    *,
    succeeded: bool,
    error_message: str | None = None,
) -> None:
    attempt_time = datetime.now(timezone.utc)
    if notification.delivery_status in _QUIET_HOURS_STATUSES:
        # A quiet-hours decision is terminal. Overwriting it with "failed" would
        # hand the retry sweep a row it may deliver once the window closes.
        return
    notification.delivery_attempts += 1
    notification.delivery_last_attempt_at = attempt_time
    if succeeded:
        notification.delivery_status = DELIVERY_STATUS_DELIVERED
        notification.delivery_last_error = None
        notification.delivery_completed_at = attempt_time
        return

    notification.delivery_status = DELIVERY_STATUS_FAILED
    notification.delivery_last_error = _normalized_delivery_error(error_message)
    notification.delivery_completed_at = None


def _persist_delivery_outcome(
    db: Session,
    payload: NotificationDeliveryPayload,
    *,
    succeeded: bool,
    error_message: str | None = None,
) -> None:
    if not payload.nid:
        return

    try:
        notification = db.query(Notification).filter(Notification.nid == payload.nid).first()
        if notification is None:
            return
        # ``expire_on_commit=False`` keeps a row the session loaded earlier at its
        # old status, and the scheduler suppresses quiet-hours rows through its own
        # session. Read the current value so a finished attempt cannot overwrite it.
        db.refresh(notification)
        _mark_delivery_outcome(
            notification,
            succeeded=succeeded,
            error_message=error_message,
        )
        db.commit()
    except Exception:
        db.rollback()
        logger.exception(
            "Failed to persist delivery outcome for notification %s",
            payload.nid,
        )


def _persist_quiet_hours_status(nid: str | None, status: str, db: Session) -> bool:
    """Persist a terminal quiet-hours outcome so the retry sweep cannot resend it.

    ``retry_pending_notification_deliveries`` picks up every ``pending`` or
    ``failed`` row and re-evaluates the window, so a decision that never reaches
    the database turns "skipped while the recipient is resting" into "delivered
    an hour later". The caller's session is tried first (it already holds the
    row's locks), then a short-lived one, because a failed channel send can leave
    the delivery session itself unable to commit.
    """
    if not nid:
        return True

    completed_at = datetime.now(timezone.utc)

    def write(session: Session) -> None:
        session.execute(
            update(Notification)
            .where(Notification.nid == nid)
            .values(
                delivery_status=status,
                delivery_last_error=None,
                delivery_completed_at=completed_at,
            )
        )
        session.commit()

    try:
        write(db)
        return True
    except Exception:  # noqa: BLE001 - roll back to release locks, then retry elsewhere
        db.rollback()
        logger.error("Failed to persist %s quiet-hours outcome for notification %s", status, nid)

    for attempt in range(_QUIET_HOURS_WRITE_ATTEMPTS):
        session = None
        try:
            session = SessionLocal()
            write(session)
            return True
        except Exception:  # noqa: BLE001 - keep trying, the row must not stay pending
            if session is not None:
                session.rollback()
            logger.error(
                "Failed to persist %s quiet-hours outcome for notification %s on a fresh session "
                "(attempt %d/%d)",
                status,
                nid,
                attempt + 1,
                _QUIET_HOURS_WRITE_ATTEMPTS,
            )
        finally:
            if session is not None:
                session.close()
    return False


def _delivery_is_settled(db: Session, nid: str | None) -> bool:
    """Whether this notification already reached a terminal status.

    Read from the table rather than the queued snapshot: the worker can hold a
    payload long enough for the scheduler to suppress it while the recipient's
    quiet-hours window opens, and delivering on the snapshot would then send
    something the recipient was meant to sleep through — and record it as
    delivered. An unreadable row is treated as settled so the pass is skipped;
    the row stays retryable and a later sweep decides again.
    """
    if not nid:
        return False
    try:
        row = db.query(Notification.delivery_status).filter(Notification.nid == nid).first()
    except Exception:  # noqa: BLE001 - never send against a row we cannot read
        db.rollback()
        logger.warning("Could not read delivery status for notification %s", nid)
        return True
    status = row[0] if row is not None else None
    if status in _TERMINAL_DELIVERY_STATUSES:
        logger.info("Skipping notification %s already recorded as %s", nid, status)
        return True
    return False


def _retryable_delivery_payloads(*, limit: int = 100) -> list[NotificationDeliveryPayload]:
    db = SessionLocal()
    try:
        notifications = (
            db.query(Notification)
            .filter(Notification.delivery_status.in_(_RETRYABLE_DELIVERY_STATUSES))
            .order_by(Notification.created_at.asc(), Notification.id.asc())
            .limit(limit)
            .all()
        )
        return [_snapshot_notification(notification) for notification in notifications]
    finally:
        db.close()


def retry_pending_notification_deliveries(*, limit: int = 100) -> int:
    payloads = _retryable_delivery_payloads(limit=limit)
    if not payloads:
        return 0
    deliver_notification_payloads(payloads)
    return len(payloads)


@event.listens_for(Session, "after_flush_postexec")
def _prepare_pending_notification_payloads(session: Session, _flush_context) -> None:
    pending: list[Notification] = session.info.get(_PENDING_NOTIFICATION_OBJECTS_KEY, [])
    if not pending:
        return

    payloads: list[NotificationDeliveryPayload] = session.info.setdefault(
        _PENDING_NOTIFICATION_PAYLOADS_KEY,
        [],
    )
    prepared: set[str] = session.info.setdefault(_PENDING_NOTIFICATION_PREPARED_KEY, set())
    remaining: list[Notification] = []
    for notification in pending:
        if not notification.nid:
            remaining.append(notification)
            continue
        if notification.nid in prepared:
            continue
        payloads.append(_snapshot_notification(notification))
        prepared.add(notification.nid)

    if remaining:
        session.info[_PENDING_NOTIFICATION_OBJECTS_KEY] = remaining
    else:
        session.info.pop(_PENDING_NOTIFICATION_OBJECTS_KEY, None)


# External delivery (SMTP/WebPush/FCM) is blocking network IO. Committed
# payloads are handed to a single background worker thread so request
# threads and the event loop never wait on external services; failures
# are later retried by retry_pending_notification_deliveries().
_DELIVERY_QUEUE: queue.Queue[list[NotificationDeliveryPayload]] = queue.Queue()
_DELIVERY_WORKER_STARTED = threading.Event()
_DELIVERY_WORKER_LOCK = threading.Lock()


def _delivery_worker() -> None:
    while True:
        payloads = _DELIVERY_QUEUE.get()
        try:
            deliver_notification_payloads(payloads)
        except Exception:
            logger.exception("Failed to deliver committed notifications")
        finally:
            _DELIVERY_QUEUE.task_done()


def _enqueue_notification_delivery(payloads: list[NotificationDeliveryPayload]) -> None:
    _DELIVERY_QUEUE.put(payloads)
    if not _DELIVERY_WORKER_STARTED.is_set():
        with _DELIVERY_WORKER_LOCK:
            if not _DELIVERY_WORKER_STARTED.is_set():
                threading.Thread(
                    target=_delivery_worker,
                    name="notification-delivery",
                    daemon=True,
                ).start()
                _DELIVERY_WORKER_STARTED.set()


@event.listens_for(Session, "after_commit")
def _deliver_pending_notifications_after_commit(session: Session) -> None:
    payloads: list[NotificationDeliveryPayload] = list(
        session.info.get(_PENDING_NOTIFICATION_PAYLOADS_KEY, [])
    )
    _clear_session_delivery_state(session)
    if not payloads:
        return
    try:
        _enqueue_notification_delivery(payloads)
    except Exception:
        logger.exception("Failed to enqueue committed notifications for delivery")


@event.listens_for(Session, "after_rollback")
def _clear_pending_notifications_after_rollback(session: Session) -> None:
    _clear_session_delivery_state(session)


def _recipient_email(recipient: User) -> str | None:
    if recipient.role == UserRole.partner_a:
        return settings.notification_push_email_partner_a or None
    if recipient.role == UserRole.partner_b:
        return settings.notification_push_email_partner_b or None
    return None


def _send_email(*, to_addr: str, subject: str, body: str) -> bool:
    """Hand one message to SMTP; ``False`` means nothing left the server."""
    if not settings.notification_smtp_host:
        logger.warning("Email push skipped: NOTIFICATION_SMTP_HOST is not configured.")
        return False

    message = EmailMessage()
    message["Subject"] = subject
    message["From"] = settings.notification_smtp_from or settings.notification_smtp_user or "noreply@love-node"
    message["To"] = to_addr
    message.set_content(body)

    with smtplib.SMTP(settings.notification_smtp_host, settings.notification_smtp_port, timeout=30) as smtp:
        if settings.notification_smtp_use_tls:
            smtp.starttls()
        if settings.notification_smtp_user:
            smtp.login(settings.notification_smtp_user, settings.notification_smtp_password)
        smtp.send_message(message)
    return True


def _deliver_email(recipient: User, payload: NotificationDeliveryPayload) -> bool:
    """Return whether an email actually left the server."""
    if payload.type not in _SCHEDULED_TYPES:
        return False
    if not settings.notification_push_email_enabled:
        return False

    to_addr = _recipient_email(recipient)
    if not to_addr:
        return False

    subject = payload.title
    lines = [payload.title]
    if payload.body:
        lines.append("")
        lines.append(payload.body)
    if payload.link:
        lines.extend(["", f"打开：{payload.link}"])
    return _send_email(to_addr=to_addr, subject=subject, body="\n".join(lines))


def _push_subscription_info(item: PushSubscription) -> dict[str, object]:
    return {
        "endpoint": item.endpoint,
        "keys": {
            "p256dh": item.p256dh,
            "auth": item.auth,
        },
    }


def _web_push_enabled() -> bool:
    return settings.web_push_enabled and settings.web_push_configured and webpush is not None


def web_push_runtime_ready() -> bool:
    return _web_push_enabled()


def _fcm_enabled() -> bool:
    return settings.fcm_push_enabled and settings.fcm_configured and firebase_admin is not None


def fcm_dependency_available() -> bool:
    return firebase_admin is not None


def fcm_runtime_ready() -> bool:
    return _fcm_app() is not None and messaging is not None


def _fcm_app():
    global _FCM_APP
    if not _fcm_enabled():
        return None
    if _FCM_APP is not None:
        return _FCM_APP

    try:
        _FCM_APP = firebase_admin.get_app(_FCM_APP_NAME)
        return _FCM_APP
    except ValueError:
        pass

    try:
        cred_payload = settings.fcm_service_account_json.strip()
        if cred_payload:
            cred = credentials.Certificate(json.loads(cred_payload))
        else:
            cred = credentials.Certificate(settings.fcm_service_account_file.strip())
        _FCM_APP = firebase_admin.initialize_app(cred, name=_FCM_APP_NAME)
        return _FCM_APP
    except Exception:
        logger.exception("FCM push initialization failed")
        return None


def _mark_push_failure(item: PushSubscription, *, deactivate: bool) -> None:
    item.fail_count += 1
    if deactivate:
        item.is_active = False


def _mark_fcm_failure(item: FcmDeviceToken, *, deactivate: bool) -> None:
    item.fail_count += 1
    if deactivate:
        item.is_active = False


def _deliver_web_push(
    db: Session,
    recipient: User,
    payload: NotificationDeliveryPayload,
) -> bool:
    """Return whether at least one web push went out."""
    if not _web_push_enabled():
        return False

    subscriptions = (
        db.query(PushSubscription)
        .filter(
            PushSubscription.user_id == recipient.id,
            PushSubscription.is_active.is_(True),
        )
        .all()
    )
    if not subscriptions:
        return False

    vapid_claims = {"sub": settings.web_push_subject}
    data = json.dumps(payload.to_push_data(), ensure_ascii=False)
    needs_commit = False
    sent = False
    failed_sids: list[str] = []
    for item in subscriptions:
        # Re-check the destination before POSTing: rows may predate the
        # registration policy or have arrived via a backup restore, and this
        # loop is where the server would actually issue the outbound request.
        if not is_deliverable_web_push_endpoint(item.endpoint):
            item.is_active = False
            needs_commit = True
            logger.warning(
                "Deactivating push subscription %s with an unsafe endpoint host",
                item.sid,
            )
            continue
        try:
            webpush(
                subscription_info=_push_subscription_info(item),
                data=data,
                vapid_private_key=settings.web_push_vapid_private_key,
                vapid_claims=vapid_claims,
            )
            item.fail_count = 0
            sent = True
        except WebPushException as exc:
            status_code = getattr(getattr(exc, "response", None), "status_code", None)
            _mark_push_failure(item, deactivate=status_code in {404, 410})
            needs_commit = True
            failed_sids.append(item.sid)
            logger.warning(
                "Web push delivery failed for subscription %s with status %s",
                item.sid,
                status_code,
            )
        except Exception:
            _mark_push_failure(item, deactivate=False)
            needs_commit = True
            failed_sids.append(item.sid)
            logger.exception("Web push delivery crashed for subscription %s", item.sid)

    if needs_commit:
        db.commit()
    if failed_sids:
        raise RuntimeError(f"web push failed for {len(failed_sids)} subscription(s)")
    return sent


def _fcm_data(payload: NotificationDeliveryPayload) -> dict[str, str]:
    return {
        key: "" if value is None else str(value)
        for key, value in payload.to_push_data().items()
    }


def _deliver_fcm_push(
    db: Session,
    recipient: User,
    payload: NotificationDeliveryPayload,
) -> bool:
    """Return whether at least one FCM message went out."""
    app = _fcm_app()
    if app is None or messaging is None:
        return False

    tokens = (
        db.query(FcmDeviceToken)
        .filter(
            FcmDeviceToken.user_id == recipient.id,
            FcmDeviceToken.is_active.is_(True),
        )
        .all()
    )
    if not tokens:
        return False

    needs_commit = False
    sent = False
    failed_tids: list[str] = []
    data = _fcm_data(payload)
    android = messaging.AndroidConfig(priority="high")
    for item in tokens:
        try:
            message = messaging.Message(
                token=item.token,
                data=data,
                android=android,
            )
            messaging.send(message, app=app)
            item.fail_count = 0
            sent = True
        except Exception as exc:
            deactivate = exc.__class__.__name__ in {
                "UnregisteredError",
                "SenderIdMismatchError",
                "InvalidArgumentError",
            }
            _mark_fcm_failure(item, deactivate=deactivate)
            needs_commit = True
            failed_tids.append(item.tid)
            logger.warning(
                "FCM delivery failed for token %s: %s",
                item.tid,
                exc.__class__.__name__,
            )

    if needs_commit:
        db.commit()
    if failed_tids:
        raise RuntimeError(f"FCM push failed for {len(failed_tids)} device(s)")
    return sent


def _quiet_hours_blocks(db: Session, recipient: User) -> bool:
    """Quiet-hours check that re-reads the recipient's preferences first.

    The delivery session lives across the whole queue and ``SessionLocal`` uses
    ``expire_on_commit=False``, so preferences committed by another session (the
    partner toggling quiet hours while an SMTP send is in flight) stay invisible
    on the cached object without an explicit refresh.
    """
    try:
        db.refresh(recipient, ["timezone", "quiet_hours_start", "quiet_hours_end"])
    except Exception:  # noqa: BLE001 - a stale read is better than no delivery
        logger.warning("Could not refresh quiet-hours settings for user %s", getattr(recipient, "id", None))
    return in_quiet_hours(recipient)


def deliver_notification_payload(
    db: Session,
    payload: NotificationDeliveryPayload,
) -> str:
    """Deliver one notification to external channels.

    Returns ``DELIVERY_STATUS_SUPPRESSED`` when nothing left the server before
    the recipient's quiet-hours window applied (the in-app row stays unread),
    ``DELIVERY_STATUS_PARTIAL`` when a slow channel crossed the boundary (what
    went out stays out, the remaining channels are skipped), and
    ``DELIVERY_STATUS_DELIVERED`` otherwise.
    """
    recipient = db.query(User).filter(User.id == payload.recipient_id).first()
    if recipient is None:
        return DELIVERY_STATUS_DELIVERED
    if _quiet_hours_blocks(db, recipient):
        return DELIVERY_STATUS_SUPPRESSED

    # `is not False` because a helper reports "nothing sent" only by returning
    # False; test doubles and legacy stubs that return None count as a send.
    # Re-check before each channel: a slow synchronous email can cross the
    # quiet-hours boundary and must stop the channels that haven't started.
    email_sent = _deliver_email(recipient, payload) is not False
    if _quiet_hours_blocks(db, recipient):
        return DELIVERY_STATUS_PARTIAL if email_sent else DELIVERY_STATUS_SUPPRESSED
    push_sent = _deliver_web_push(db, recipient, payload) is not False
    if _quiet_hours_blocks(db, recipient):
        if email_sent or push_sent:
            return DELIVERY_STATUS_PARTIAL
        return DELIVERY_STATUS_SUPPRESSED
    _deliver_fcm_push(db, recipient, payload)
    return DELIVERY_STATUS_DELIVERED


def _apply_delivery_outcome(db: Session, payload: NotificationDeliveryPayload, outcome: str | None) -> None:
    """Record how the delivery pass ended, keeping quiet hours terminal."""
    if outcome in _QUIET_HOURS_STATUSES:
        _persist_quiet_hours_status(payload.nid, outcome, db)
        return
    # Mocks and legacy callers returning None count as delivered.
    _persist_delivery_outcome(db, payload, succeeded=True)


def deliver_notification_payloads(payloads: list[NotificationDeliveryPayload]) -> None:
    if not payloads:
        return

    db = SessionLocal()
    try:
        for payload in payloads:
            if _delivery_is_settled(db, payload.nid):
                continue
            try:
                outcome = deliver_notification_payload(db, payload)
            except Exception as exc:
                db.rollback()
                _persist_delivery_outcome(
                    db,
                    payload,
                    succeeded=False,
                    error_message=str(exc) or exc.__class__.__name__,
                )
                logger.exception(
                    "Failed to deliver notification %s to external channels",
                    payload.nid,
                )
            else:
                _apply_delivery_outcome(db, payload, outcome)
    finally:
        db.close()


def deliver_scheduled_notification(db: Session, notification: Notification) -> None:
    if _delivery_is_settled(db, notification.nid):
        return
    outcome = deliver_notification_payload(db, _snapshot_notification(notification))
    if outcome not in _QUIET_HOURS_STATUSES:
        return

    notification.delivery_status = outcome
    notification.delivery_last_error = None
    notification.delivery_completed_at = datetime.now(timezone.utc)
    try:
        db.commit()
    except Exception:  # noqa: BLE001 - the terminal decision must survive this session
        db.rollback()
        logger.exception(
            "Failed to persist %s for scheduled notification %s",
            outcome,
            notification.nid,
        )
        _persist_quiet_hours_status(notification.nid, outcome, db)


def deliver_scheduled_notifications(db: Session, notifications: list[Notification]) -> None:
    for notification in notifications:
        deliver_scheduled_notification(db, notification)
