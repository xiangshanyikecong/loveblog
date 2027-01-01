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

"""Client for the privileged updater sidecar plus the upgrade task registry.

Why this exists as a separate process: the backend container runs as uid 10001
on a read-only root filesystem with ``cap_drop: ALL`` and no docker socket
(``docker-compose.prod.yml``), so it *cannot* upgrade itself, and mounting the
socket into it would silently grant container escape to the whole API. The
sidecar holds that privilege, accepts only two whitelisted actions, and is the
only component that talks to docker.

Task state lives in Redis (not in memory) because upgrading restarts this very
process: the record written before ``deploy.sh`` runs must survive it so the
admin panel can pick the task back up afterwards and ask the sidecar — which is
in a separate compose project and therefore never recreated by the upgrade — how
it went.
"""

from __future__ import annotations

import json
import logging
import re
import secrets
import threading
import time
from datetime import datetime, timezone
from typing import Any

import httpx

from app.core.config import settings
from app.db.redis import get_redis

logger = logging.getLogger(__name__)

TASK_RECORD_KEY = "update:task:current"
TASK_LOCK_KEY = "update:task:lock"
TASK_RECORD_TTL_SECONDS = 7 * 24 * 3600
# Guards against a lock leaking forever if the sidecar dies mid-upgrade without
# ever reporting a terminal state.
TASK_LOCK_TTL_SECONDS = 2 * 3600
# Beyond this the sidecar has clearly lost the task (it does not answer for the
# id any more) and the record is reported as aborted.
TASK_ABANDON_AFTER_SECONDS = 30 * 60

LOG_TAIL_LINES = 200
LOG_TAIL_BYTES = 64 * 1024

STATE_QUEUED = "queued"
STATE_RUNNING = "running"
STATE_SUCCEEDED = "succeeded"
STATE_FAILED = "failed"
STATE_ABORTED = "aborted"
TERMINAL_STATES = {STATE_SUCCEEDED, STATE_FAILED, STATE_ABORTED}

ACTION_APPLY = "apply"
ACTION_REDEPLOY = "redeploy"
ALLOWED_ACTIONS = {ACTION_APPLY, ACTION_REDEPLOY}

_TASK_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")

_mem_lock = threading.Lock()
_mem_store: dict[str, tuple[float, Any]] = {}


class UpdaterError(Exception):
    """Base class; ``code`` maps to an HTTP status for the API layer."""

    def __init__(self, code: str, message: str = "") -> None:
        super().__init__(message or code)
        self.code = code
        self.message = message or code


class UpdaterNotConfigured(UpdaterError):
    def __init__(self, message: str = "updater_not_configured") -> None:
        super().__init__("updater_not_configured", message)


class UpdaterUnavailable(UpdaterError):
    def __init__(self, message: str = "updater_unreachable") -> None:
        super().__init__("updater_unreachable", message)


class UpdaterRejected(UpdaterError):
    """The sidecar answered 4xx: busy, bad target, bad token."""


# ── Best-effort store (Redis + in-process fallback) ─────────────────────────
def _mem_get(key: str) -> Any | None:
    with _mem_lock:
        entry = _mem_store.get(key)
        if entry is None:
            return None
        expires_at, value = entry
        if expires_at < time.time():
            _mem_store.pop(key, None)
            return None
        return value


def _mem_set(key: str, value: Any, ttl_seconds: int) -> None:
    with _mem_lock:
        _mem_store[key] = (time.time() + max(1, ttl_seconds), value)


def _mem_take(key: str) -> Any | None:
    with _mem_lock:
        entry = _mem_store.pop(key, None)
    if entry is None:
        return None
    expires_at, value = entry
    return value if expires_at >= time.time() else None


def _store_get(key: str) -> Any | None:
    try:
        raw = get_redis().get(key)
    except Exception:
        logger.debug("Update task store read failed for %s", key, exc_info=True)
        return _mem_get(key)
    if raw is None:
        return None
    try:
        return json.loads(raw)
    except (TypeError, ValueError):
        return None


def _store_set(key: str, value: Any, ttl_seconds: int) -> None:
    try:
        get_redis().setex(key, ttl_seconds, json.dumps(value, ensure_ascii=False, default=str))
    except Exception:
        logger.debug("Update task store write failed for %s", key, exc_info=True)
    _mem_set(key, value, ttl_seconds)


def _store_delete(key: str) -> None:
    try:
        get_redis().delete(key)
    except Exception:
        logger.debug("Update task store delete failed for %s", key, exc_info=True)
    with _mem_lock:
        _mem_store.pop(key, None)


# ── Single-flight lock ──────────────────────────────────────────────────────
# Compare-and-delete: a task may only free the slot it still owns. Freeing it
# unconditionally would let a late poll of an abandoned upgrade release the lock a
# *newer* task just claimed — i.e. two deploys running at once.
_LOCK_RELEASE_LUA = """
if redis.call('get', KEYS[1]) == ARGV[1] then
    return redis.call('del', KEYS[1])
end
return 0
"""


def acquire_lock(task_id: str) -> bool:
    """Claim the "one upgrade at a time" slot; False when one is already running."""
    try:
        claimed = get_redis().set(TASK_LOCK_KEY, task_id, nx=True, ex=TASK_LOCK_TTL_SECONDS)
        if claimed:
            return True
        # Redis answers for the lock: only trust "busy" when the stored id is a
        # different task, otherwise a re-entrant call would deadlock the retry.
        held = get_redis().get(TASK_LOCK_KEY)
        if isinstance(held, bytes):
            held = held.decode("utf-8", "replace")
        return bool(held) and held == task_id
    except Exception:
        logger.debug("Update lock fell back to in-process store", exc_info=True)
    with _mem_lock:
        entry = _mem_store.get(TASK_LOCK_KEY)
        if entry is not None:
            expires_at, held = entry
            if expires_at >= time.time():
                return held == task_id
        _mem_store[TASK_LOCK_KEY] = (time.time() + TASK_LOCK_TTL_SECONDS, task_id)
        return True


def release_lock(task_id: str | None = None) -> None:
    """Release the slot. With a ``task_id`` only that task's hold is dropped."""
    if task_id is None:
        _store_delete(TASK_LOCK_KEY)
        return
    try:
        get_redis().eval(_LOCK_RELEASE_LUA, 1, TASK_LOCK_KEY, task_id)
    except Exception:
        logger.debug("Update lock release fell back to in-process store", exc_info=True)
    with _mem_lock:
        entry = _mem_store.get(TASK_LOCK_KEY)
        if entry is not None and entry[1] == task_id:
            _mem_store.pop(TASK_LOCK_KEY, None)


# ── Task registry ───────────────────────────────────────────────────────────
def new_task_id() -> str:
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
    return f"upd-{stamp}-{secrets.token_hex(3)}"


def save_task(record: dict) -> None:
    _store_set(TASK_RECORD_KEY, record, TASK_RECORD_TTL_SECONDS)


# Same compare-before-write idea as the lock, on the record side: the record slot
# holds only one task, and a late poll of an abandoned upgrade must not overwrite
# the record of the task that replaced it.
_RECORD_SAVE_LUA = """
local current = redis.call('get', KEYS[1])
if current then
    local ok, obj = pcall(cjson.decode, current)
    if ok and obj and obj['task_id'] and obj['task_id'] ~= ARGV[2] then
        return 0
    end
end
redis.call('setex', KEYS[1], ARGV[3], ARGV[1])
return 1
"""


def save_task_if_current(record: dict) -> bool:
    """Persist progress unless a newer task already owns the record slot."""
    task_id = str(record.get("task_id") or "")
    try:
        saved = get_redis().eval(
            _RECORD_SAVE_LUA,
            1,
            TASK_RECORD_KEY,
            json.dumps(record, ensure_ascii=False, default=str),
            task_id,
            TASK_RECORD_TTL_SECONDS,
        )
        if saved:
            _mem_set(TASK_RECORD_KEY, record, TASK_RECORD_TTL_SECONDS)
            return True
        return False  # Redis says a different task owns the slot
    except Exception:
        logger.debug("Update record write fell back to in-process store", exc_info=True)
    current = _mem_get(TASK_RECORD_KEY)
    if isinstance(current, dict) and str(current.get("task_id") or "") not in ("", task_id):
        return False
    save_task(record)
    return True


def get_task_record() -> dict | None:
    record = _store_get(TASK_RECORD_KEY)
    return record if isinstance(record, dict) else None


def _client() -> httpx.Client:
    return httpx.Client(
        base_url=settings.updater_base_url.strip().rstrip("/"),
        timeout=settings.updater_timeout_seconds,
        headers={"Authorization": f"Bearer {settings.updater_token.strip()}"},
    )


def is_configured() -> bool:
    return bool(settings.updater_base_url.strip() and settings.updater_token.strip())


def probe() -> tuple[bool, str | None]:
    """``(available, reason)`` — reason is ``not_configured`` / ``unreachable``."""
    if not is_configured():
        return False, "not_configured"
    try:
        with _client() as client:
            response = client.get("/healthz")
            response.raise_for_status()
    except Exception as exc:
        logger.info("Updater probe failed: %s", exc)
        return False, "unreachable"
    return True, None


def _truncate_tail(lines: Any) -> list[str]:
    if not isinstance(lines, list):
        return []
    cleaned = [str(line)[:2000] for line in lines][-LOG_TAIL_LINES:]
    total = 0
    kept: list[str] = []
    for line in reversed(cleaned):
        total += len(line) + 1
        if total > LOG_TAIL_BYTES:
            break
        kept.append(line)
    return list(reversed(kept))


def _mark_rejected(record: dict, message: str) -> None:
    """Record a refusal so the panel shows *why* nothing is running.

    Without this the queued record saved before dispatch would linger, and the
    next poll would report a task that was never started.
    """
    record["state"] = STATE_FAILED
    record["message"] = message[:500]
    save_task_if_current(record)


def start_task(*, task_id: str, action: str, target_version: str, started_by: str) -> dict:
    """Hand the job to the sidecar and return the local task record.

    The sidecar forks ``deploy.sh`` and answers immediately: the backend is
    restarted by the very upgrade it just requested, so nothing here may block on
    completion.
    """
    if action not in ALLOWED_ACTIONS:
        raise UpdaterRejected("invalid_action", f"unsupported action {action!r}")
    if not _TASK_ID_RE.match(task_id):
        raise UpdaterRejected("invalid_task_id", "malformed task id")
    if not is_configured():
        raise UpdaterNotConfigured()

    record = {
        "task_id": task_id,
        "action": action,
        "target_version": target_version,
        "state": STATE_QUEUED,
        "started_at": time.time(),
        "started_by": started_by[:60],
    }
    # Persist *before* dispatching. The upgrade restarts this very process, and a
    # request that dies in transit (connection reset after the sidecar forked
    # deploy.sh) would otherwise leave no trace of a deployment that is really
    # running — the panel would show "no task" while the site goes down.
    save_task(record)

    try:
        with _client() as client:
            response = client.post(
                "/v1/tasks",
                json={
                    "task_id": task_id,
                    "action": action,
                    "target_version": target_version,
                },
            )
    except Exception as exc:
        # A transport error proves nothing: the sidecar may have accepted the task
        # and forked deploy.sh before the reply was lost. Ask it before calling
        # this a failure — the alternative is telling the operator nothing happened
        # while the site is being redeployed.
        live = _from_updater(task_id)
        if isinstance(live, dict) and not live.get("_probe_failed"):
            record["state"] = STATE_RUNNING
            save_task_if_current(record)
            logger.warning(
                "Dispatch reply lost for task %s, but the updater has the task: %s",
                task_id,
                exc,
            )
            return record
        if live is None:
            _mark_rejected(record, f"updater 未接受任务：{exc}")
        # Otherwise the sidecar is unreachable and nothing more is known: the
        # queued record saved above stays as-is so the next /state poll can
        # reconcile it. The sidecar enforces its own single-flight slot, so
        # releasing our lock cannot let a second deploy start behind its back.
        raise UpdaterUnavailable(f"updater unreachable: {exc}") from exc

    if response.status_code == 401:
        _mark_rejected(record, "updater 拒绝了凭据（令牌不一致）")
        raise UpdaterRejected("updater_unauthorized", "updater token rejected")
    if response.status_code == 409:
        _mark_rejected(record, "updater 正在跑另一个任务")
        raise UpdaterRejected("update_in_progress", "updater is already running a task")
    if response.status_code >= 400:
        _mark_rejected(record, f"updater 返回 {response.status_code}")
        raise UpdaterRejected("updater_rejected", f"updater answered {response.status_code}")

    payload = response.json() if response.content else {}
    if isinstance(payload, dict) and payload.get("task_id"):
        record["task_id"] = str(payload["task_id"])[:64]
    record["state"] = STATE_RUNNING
    save_task(record)
    return record


def _from_updater(task_id: str) -> dict | None:
    if not is_configured() or not _TASK_ID_RE.match(task_id):
        return None
    try:
        with _client() as client:
            response = client.get(f"/v1/tasks/{task_id}")
        if response.status_code == 404:
            return None
        response.raise_for_status()
        payload = response.json()
    except Exception as exc:
        logger.info("Updater task lookup failed for %s: %s", task_id, exc)
        return {"_probe_failed": True}
    if not isinstance(payload, dict):
        return {"_probe_failed": True}
    return payload


def resolve_task() -> dict | None:
    """Merge the durable record with live sidecar progress.

    Returns the admin-facing task dict, or None when no task was ever started.
    Terminal states observed here also free the single-flight lock so the next
    upgrade can be requested without waiting out the lock TTL.
    """
    record = get_task_record()
    if not isinstance(record, dict):
        return None

    task_id = str(record.get("task_id") or "")
    age_seconds = time.time() - float(record.get("started_at") or 0.0)
    live = _from_updater(task_id)

    merged = {
        "task_id": task_id,
        "action": record.get("action"),
        "target_version": record.get("target_version"),
        "state": record.get("state") or STATE_QUEUED,
        "started_at": record.get("started_at"),
        "updated_at": None,
        "exit_code": None,
        "message": None,
        "log_tail": [],
        "started_by": record.get("started_by"),
    }

    if isinstance(live, dict) and live.get("_probe_failed"):
        # Sidecar unreachable: keep the last known state, the upgrade may well be
        # in flight and about to restart us.
        if merged["state"] == STATE_QUEUED:
            merged["state"] = STATE_RUNNING
        merged["message"] = "无法读取升级器状态，升级可能仍在进行"
        return merged

    if live is None:
        # The sidecar no longer knows this task — it was restarted mid-flight.
        if merged["state"] in TERMINAL_STATES:
            # A refusal we recorded ourselves (never accepted upstream): keep our
            # own reason instead of inventing "lost the task record".
            merged["message"] = str(record.get("message") or "")[:500] or None
            release_lock(task_id)
            return merged
        if age_seconds > TASK_ABANDON_AFTER_SECONDS:
            merged["state"] = STATE_ABORTED
            merged["message"] = "升级器已丢失该任务记录（可能已重启），请查看服务器日志"
            release_lock(task_id)
            record["state"] = STATE_ABORTED
            save_task_if_current(record)
        return merged

    state = str(live.get("state") or merged["state"])
    if state in {STATE_RUNNING, STATE_SUCCEEDED, STATE_FAILED, STATE_ABORTED}:
        merged["state"] = state
    merged["message"] = str(live.get("message") or "")[:500] or None
    merged["updated_at"] = live.get("updated_at")
    merged["exit_code"] = live.get("exit_code")
    merged["log_tail"] = _truncate_tail(live.get("log_tail"))

    if state in TERMINAL_STATES:
        first_observation = str(record.get("state") or "") != state
        release_lock(task_id)
        if state == STATE_SUCCEEDED and first_observation:
            # Invalidate once. Doing it on every poll would throw away the fresh
            # "already on latest" answer seconds after the upgrade finished,
            # making each panel refresh hit the GitHub API again.
            from app.services.update_check import invalidate_cache

            invalidate_cache()
        record["state"] = state
        save_task_if_current(record)

    return merged
