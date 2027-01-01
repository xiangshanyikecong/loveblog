#!/usr/bin/env python3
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

"""Privileged updater sidecar: the only component that can run a deployment.

Why a sidecar at all: the backend container is deliberately unprivileged
(non-root, read-only rootfs, ``cap_drop: ALL``, no docker socket), so it must
not gain the ability to escape its own sandbox just to answer an admin button.
This process holds that power in a much smaller, single-purpose attack surface:

* no host port is published — reachable only on the internal docker network;
* every request except ``/healthz`` needs ``Authorization: Bearer $UPDATER_TOKEN``
  (compared in constant time);
* exactly two actions exist, each mapped to a **fixed argv list** — nothing from
  the request is ever interpolated into a shell string, and the version segment
  must match a strict character class before it is used at all;
* one task at a time.

It lives outside the main compose project on purpose: the main stack is started
with ``up -d --remove-orphans``, which would otherwise recreate (or kill) the
very container running the upgrade mid-flight.

Standard library only, so this image adds no dependency to audit.
"""

from __future__ import annotations

import hmac
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

DEFAULT_PORT = 8090
MAX_BODY_BYTES = 8 * 1024
LOG_TAIL_LINES = 200
TOKEN_MIN_LENGTH = 16

REPO_DIR = Path(os.environ.get("REPO_DIR", "/repo")).resolve()
STATE_DIR = Path(os.environ.get("STATE_DIR", "/state")).resolve()
TOKEN = os.environ.get("UPDATER_TOKEN", "").strip()
PORT = int(os.environ.get("UPDATER_PORT", str(DEFAULT_PORT)))

TASK_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")
# A version/tag segment: digits first, then only characters that are inert both as
# a git ref and as a docker tag (note: '+' is legal semver but illegal in a docker
# tag, and this version becomes an image tag too). Anything else (space, slash,
# semicolon, backtick, dollar, dot-dot…) is rejected before it reaches argv.
VERSION_RE = re.compile(r"^[0-9][0-9A-Za-z.-]{0,39}$")

_STATE_LOCK = threading.Lock()
_ACTIVE: dict | None = None
# 终态但写不进状态卷的任务：按 task_id 保留一份可查的终态并周期性重试落盘。
# 只留终态、按 id 建索引，是为了让"部署已结束却永远显示 running"不再需要重启容器
# 才能恢复（重启对账会把遗留 running 改判 aborted，但那是下一次启动才发生的事）。
_PENDING_TERMINAL: dict[str, dict] = {}
PENDING_RETRY_SECONDS = 15
PENDING_RETRY_LIMIT = 40


class Rejected(Exception):
    def __init__(self, status_code: int, message: str) -> None:
        super().__init__(message)
        self.status_code = status_code
        self.message = message


# ── Command whitelist ───────────────────────────────────────────────────────
def build_command(action: str, target_version: str) -> list[str]:
    """Map an action to its fixed argv. Never returns a string (no shell)."""
    if action == "redeploy":
        return ["bash", "./deploy.sh", "--no-pull"]
    if action == "apply":
        if not VERSION_RE.match(target_version or ""):
            raise Rejected(400, "target_version is not a safe version string")
        return ["bash", "./deploy.sh", "--update", "--tag", target_version]
    raise Rejected(400, f"unsupported action {action!r}")


# ── State persistence ───────────────────────────────────────────────────────
def _state_path(task_id: str) -> Path:
    return STATE_DIR / f"{task_id}.json"


def _log_path(task_id: str) -> Path:
    return STATE_DIR / f"{task_id}.log"


def _write_state(record: dict) -> None:
    """Atomic replace: a reader must never observe a half-written document."""
    path = _state_path(record["task_id"])
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(record, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, path)


def _read_state(task_id: str) -> dict | None:
    # 终态写不进盘时（只读卷、磁盘满）进程内仍留一份：磁盘上那份要么根本没落成，
    # 要么还停在 running。让进程内的终态说话，并借每次读取再试一次持久化——管理员
    # 刷新后台页面就是在帮忙重试，不必重启容器把遗留记录改判成 aborted。
    pending = _PENDING_TERMINAL.get(task_id)
    if pending is not None:
        _flush_pending(task_id)
        return dict(pending)
    path = _state_path(task_id)
    try:
        if not path.is_file():
            return None
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return payload if isinstance(payload, dict) else None


def _flush_pending(task_id: str) -> None:
    """Re-persist a terminal record the state volume previously refused (no-op if none)."""
    if task_id not in _PENDING_TERMINAL:
        return
    with _STATE_LOCK:
        record = _PENDING_TERMINAL.get(task_id)
        if record is None:
            return
        try:
            _write_state(record)
        except OSError:
            return
        _PENDING_TERMINAL.pop(task_id, None)


def _remember_terminal(record: dict) -> None:
    """Persist the terminal record, keeping it queryable in memory when that fails.

    The single-flight slot is already free at this point, so a failed write must not
    turn into "the panel says running forever": the reader path answers from
    ``_PENDING_TERMINAL`` and a bounded retry thread keeps trying the volume.
    """
    task_id = record["task_id"]
    try:
        _write_state(record)
    except OSError as exc:
        _PENDING_TERMINAL[task_id] = dict(record)
        print(f"terminal state write failed for {task_id}: {exc!r}\n", end="", flush=True)
        _schedule_terminal_retry(task_id)
        return
    _PENDING_TERMINAL.pop(task_id, None)


def _schedule_terminal_retry(task_id: str) -> None:
    """Bounded backoff — a read-only/full/busy volume normally recovers on its own."""

    def _worker() -> None:
        for _attempt in range(PENDING_RETRY_LIMIT):
            time.sleep(PENDING_RETRY_SECONDS)
            if task_id not in _PENDING_TERMINAL:
                return
            _flush_pending(task_id)
            if task_id not in _PENDING_TERMINAL:
                print(f"terminal state persisted for {task_id} after retry\n", end="", flush=True)
                return
        print(f"giving up persisting terminal state for {task_id}\n", end="", flush=True)

    threading.Thread(target=_worker, daemon=True).start()


def _tail(task_id: str) -> list[str]:
    """Last LOG_TAIL_LINES lines, read backwards so a long log stays cheap."""
    path = _log_path(task_id)
    try:
        with path.open("rb") as handle:
            handle.seek(0, os.SEEK_END)
            size = handle.tell()
            chunk = 16 * 1024
            data = b""
            while size > 0 and data.count(b"\n") <= LOG_TAIL_LINES:
                step = min(chunk, size)
                size -= step
                handle.seek(size)
                data = handle.read(step) + data
    except OSError:
        return []
    text = data.decode("utf-8", "replace").replace("\r\n", "\n")
    lines = [line.strip()[:2000] for line in text.split("\n") if line.strip()]
    return lines[-LOG_TAIL_LINES:]


def _message_from_tail(tail: list[str]) -> str:
    return (tail[-1][:500] if tail else "")


# ── Task execution ──────────────────────────────────────────────────────────
def _monitor(proc: subprocess.Popen, record: dict) -> None:
    """Refresh liveness while the deploy runs, then record the terminal state."""
    task_id = record["task_id"]
    while proc.poll() is None:
        time.sleep(5)
        with _STATE_LOCK:
            tail = _tail(task_id)
            record.update(
                {
                    "state": "running",
                    "updated_at": _now_iso(),
                    "message": _message_from_tail(tail),
                }
            )
            # A transient state-volume error must not end the monitor: the deploy
            # is still running, and only this thread frees the single-flight slot.
            # Dying here would keep every later request at 409 until the sidecar
            # restarts, even after the deploy finished and the volume recovered.
            try:
                _write_state(record)
            except OSError as exc:
                print(f"state write failed for {task_id}: {exc!r}\n", end="", flush=True)
    exit_code = proc.returncode
    with _STATE_LOCK:
        global _ACTIVE
        tail = _tail(task_id)
        record.update(
            {
                "state": "succeeded" if exit_code == 0 else "failed",
                "updated_at": _now_iso(),
                "exit_code": exit_code,
                "message": _message_from_tail(tail)
                or ("升级完成" if exit_code == 0 else f"deploy.sh 退出码 {exit_code}"),
            }
        )
        # Free the slot *before* publishing the terminal state, inside the same
        # critical section: a reader that can see "succeeded" on disk is then
        # guaranteed the slot is already free, while no concurrent _start can slip
        # in between the two.
        if _ACTIVE and _ACTIVE.get("task_id") == task_id:
            _ACTIVE = None
        # Never let a failed write kill the thread before that cleanup; the terminal
        # record itself stays queryable (see _remember_terminal) if the volume is down.
        _remember_terminal(record)


def _start(task_id: str, action: str, target_version: str) -> dict:
    global _ACTIVE
    argv = build_command(action, target_version)

    deploy_script = REPO_DIR / "deploy.sh"
    if not deploy_script.is_file():
        raise Rejected(500, f"{deploy_script} not found — is REPO_DIR mounted?")

    with _STATE_LOCK:
        if _ACTIVE is not None:
            raise Rejected(409, "a task is already running")
        # A reused task id must not inherit an earlier run's in-memory terminal state,
        # otherwise the fresh "running" record would be answered with the old result.
        _PENDING_TERMINAL.pop(task_id, None)
        record = {
            "task_id": task_id,
            "action": action,
            "target_version": target_version,
            "state": "running",
            "started_at": time.time(),
            "started_at_iso": _now_iso(),
            "updated_at": _now_iso(),
            "exit_code": None,
            "message": "starting",
            "command": " ".join(argv),
        }
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        _write_state(record)
        _ACTIVE = record
        # Snapshot for the 202 answer: the monitor thread mutates ``record`` in
        # place, so returning it would let the caller observe a state that has
        # already moved on (and race with the writer).
        accepted = dict(record)

    # A dedicated file (not a pipe) so the log survives independently of this
    # process, and a new session so restarting this container does not take the
    # in-flight deployment down with it. Opening the log can fail too (read-only
    # /state, disk full, bad path), and that failure must release the single-flight
    # slot exactly like a failed spawn does — otherwise the updater is wedged:
    # every later request gets 409 while nothing runs.
    log_handle = None
    try:
        log_handle = _log_path(task_id).open("ab", buffering=0)
        proc = subprocess.Popen(
            argv,
            cwd=str(REPO_DIR),
            stdout=log_handle,
            stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError as exc:
        with _STATE_LOCK:
            record.update({"state": "failed", "updated_at": _now_iso(), "message": str(exc)[:500]})
            # Same rule as the monitor: a state volume that refuses writes must not
            # abort the cleanup below, or the single-flight slot stays occupied
            # forever and every later request answers 409 while nothing runs.
            _remember_terminal(record)
            if _ACTIVE and _ACTIVE.get("task_id") == task_id:
                _ACTIVE = None
        raise Rejected(500, f"failed to start deploy: {exc}") from exc
    finally:
        if log_handle is not None:
            log_handle.close()

    threading.Thread(target=_monitor, args=(proc, record), daemon=True).start()
    return accepted


def _reconcile_leftovers() -> None:
    """After a container restart, any state still claiming 'running' is a lie."""
    if not STATE_DIR.is_dir():
        return
    for path in STATE_DIR.glob("*.json"):
        record = _read_state(path.stem)
        if record and record.get("state") == "running":
            record.update(
                {
                    "state": "aborted",
                    "updated_at": _now_iso(),
                    "message": "updater restarted while the task was running; "
                    "check deploy logs on the host",
                }
            )
            _write_state(record)


def _now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


# ── HTTP surface ────────────────────────────────────────────────────────────
class Handler(BaseHTTPRequestHandler):
    server_version = "love-updater"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # noqa: A003 - stdlib hook
        sys.stdout.write("%s %s\n" % (self.address_string(), fmt % args))

    def _send(self, status_code: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def _internal_error(self, exc: BaseException) -> None:
        """Log server-side, answer with a content-free 500.

        The traceback belongs in the container log (``docker logs love-updater``);
        a body would hand an attacker file paths and library versions, and this
        service is reachable by anything on the shared docker network.
        """
        self.log_error("unhandled error on %s: %r\n%s", self.path, exc, traceback.format_exc())
        try:
            self._send(500, {"detail": "internal error"})
        except OSError:  # client vanished mid-error — nothing left to report to
            self.close_connection = True

    def _authorized(self) -> bool:
        header = self.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            return False
        presented = header[len("Bearer ") :].strip().encode("utf-8", "replace")
        return hmac.compare_digest(presented, TOKEN.encode("utf-8"))

    def _read_json(self) -> dict:
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError as exc:
            raise Rejected(400, "invalid Content-Length") from exc
        if length <= 0 or length > MAX_BODY_BYTES:
            raise Rejected(400, "body must be a small JSON object")
        raw = self.rfile.read(length)
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError) as exc:
            raise Rejected(400, "body is not valid JSON") from exc
        if not isinstance(payload, dict):
            raise Rejected(400, "body must be a JSON object")
        return payload

    def do_GET(self):  # noqa: N802 - stdlib naming
        try:
            if self.path == "/healthz":
                # Deliberately content-free: liveness for the container
                # healthcheck, with no version/path disclosure to anonymous
                # callers on the network.
                self._send(200, {"ok": True})
                return
            if not self._authorized():
                self._send(401, {"detail": "unauthorized"})
                return
            if self.path.startswith("/v1/tasks/"):
                task_id = self.path.rsplit("/", 1)[-1]
                if not TASK_ID_RE.match(task_id):
                    self._send(400, {"detail": "invalid task id"})
                    return
                record = _read_state(task_id)
                if record is None:
                    self._send(404, {"detail": "unknown task"})
                    return
                record = dict(record)
                record["log_tail"] = _tail(task_id)
                record.pop("started_at", None)  # internal clock, not contract
                self._send(200, record)
                return
            self._send(404, {"detail": "not found"})
        except Exception as exc:  # never leak a traceback body
            self._internal_error(exc)

    def do_POST(self):  # noqa: N802 - stdlib naming
        try:
            if not self._authorized():
                self._send(401, {"detail": "unauthorized"})
                return
            if self.path != "/v1/tasks":
                self._send(404, {"detail": "not found"})
                return
            body = self._read_json()
            task_id = str(body.get("task_id") or "")
            action = str(body.get("action") or "")
            target_version = str(body.get("target_version") or "").lstrip("vV")
            if not TASK_ID_RE.match(task_id):
                self._send(400, {"detail": "invalid task id"})
                return
            record = _start(task_id, action, target_version)
            self._send(
                202,
                {"task_id": record["task_id"], "state": record["state"]},
            )
        except Rejected as exc:
            self._send(exc.status_code, {"detail": exc.message})
        except Exception as exc:
            self._internal_error(exc)


def main() -> int:
    if len(TOKEN) < TOKEN_MIN_LENGTH:
        sys.stderr.write(
            "UPDATER_TOKEN missing or shorter than %d characters; refusing to "
            "start a docker-socket-capable service without auth.\n" % TOKEN_MIN_LENGTH
        )
        return 1
    if not (REPO_DIR / "deploy.sh").is_file():
        sys.stderr.write(f"REPO_DIR={REPO_DIR} has no deploy.sh; mount the checkout there.\n")
        return 1
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    _reconcile_leftovers()

    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    print(f"love-updater listening on :{PORT}, repo={REPO_DIR}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    sys.exit(main())
