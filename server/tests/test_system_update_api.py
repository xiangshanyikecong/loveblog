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

"""Regression coverage for update checking and the one-click upgrade gate.

The security-relevant assertions here are deliberately blunt: the upgrade
endpoint must refuse without a second factor, must refuse a target version the
server did not itself fetch from GitHub, must refuse when no privileged updater
is configured, and must refuse a concurrent task. Version parsing is covered too
because a wrong comparison is what turns "no update" into a needless deploy.
"""

from __future__ import annotations

import time
import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.api.deps import get_current_user
from app.core.security import get_password_hash
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models.audit_log import AuditLog
from app.models.user import User, UserRole
from app.services import update_agent as agent
from app.services import update_check as checker
from app.api.v1 import system_update as update_api

PASSWORD = "correct horse battery staple"


def _purge_state() -> None:
    """Drop both state layers: the in-process fallback and a live local Redis.

    The single-flight lock deliberately outlives a request, so a leftover lock
    (from an earlier test or an earlier run) would make every later apply answer
    "update already in progress".
    """
    agent._mem_store.clear()
    checker._mem_cache.clear()
    try:
        from app.db.redis import get_redis

        get_redis().delete(
            agent.TASK_LOCK_KEY,
            agent.TASK_RECORD_KEY,
            checker.RELEASE_CACHE_KEY,
            checker.LAST_CHECK_KEY,
        )
    except Exception:
        pass


CACHED_RELEASE = {
    "latest": {
        "tag": "v1.0.5",
        "version": "1.0.5",
        "prerelease": False,
        "name": "v1.0.5",
        "published_at": "2027-01-02T10:00:00Z",
        "html_url": "https://github.com/xiangshanyikecong/loveblog/releases/tag/v1.0.5",
        "notes": "- 修复若干问题",
        "assets": [],
    },
    "check_status": "ok",
    "check_error": None,
    "checked_at": time.time(),
}


class UpdateApiTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        Base.metadata.create_all(bind=cls.engine)
        cls.SessionLocal = sessionmaker(bind=cls.engine, autoflush=False, autocommit=False, class_=Session)

        db = cls.SessionLocal()
        try:
            partner = User(
                username="update_partner",
                nickname="Update Partner",
                role=UserRole.partner_a,
                password_hash=get_password_hash(PASSWORD),
            )
            visitor = User(
                username="update_visitor",
                nickname="Update Visitor",
                role=UserRole.visitor,
                password_hash=get_password_hash(PASSWORD),
            )
            db.add_all([partner, visitor])
            db.commit()
            db.refresh(partner)
            db.refresh(visitor)
            cls.partner_id = int(partner.id)
            cls.visitor_id = int(visitor.id)
        finally:
            db.close()

        cls._user_id = cls.partner_id

        def _get_db_override():
            db = cls.SessionLocal()
            try:
                yield db
            finally:
                db.close()

        def _get_current_user_override():
            db = cls.SessionLocal()
            try:
                user = db.query(User).filter(User.id == cls._user_id).first()
                if user is not None:
                    db.expunge(user)
                return user
            finally:
                db.close()

        app.dependency_overrides[get_db] = _get_db_override
        app.dependency_overrides[get_current_user] = _get_current_user_override

        cls._limiter_was_enabled = update_api.limiter.enabled
        update_api.limiter.enabled = False
        cls.client = TestClient(app)

    @classmethod
    def tearDownClass(cls) -> None:
        update_api.limiter.enabled = cls._limiter_was_enabled
        cls.client.close()
        app.dependency_overrides.clear()
        cls.engine.dispose()
        _purge_state()

    def setUp(self) -> None:
        _purge_state()
        type(self)._user_id = self.partner_id

    def _as(self, user_id: int):
        # The override closure installed in setUpClass reads the CLASS attribute;
        # assigning through self would create an instance shadow it never sees.
        type(self)._user_id = user_id

    # ── Version helpers (no HTTP) ───────────────────────────────────────────
    def test_tag_guard_rejects_shell_unsafe_versions(self) -> None:
        self.assertTrue(checker.is_safe_tag("1.0.5"))
        self.assertTrue(checker.is_safe_tag("1.0.4-beta.5"))
        for bad in ("", "1.0; rm -rf /", "../etc", "v1.0 && ls", "1.0\nrm", "a1.0", "1" * 60):
            self.assertFalse(checker.is_safe_tag(bad), msg=bad)

    def test_update_available_compares_prerelease_ordering(self) -> None:
        self.assertTrue(checker.update_available("1.0.4-beta.4", {"version": "1.0.4-beta.5"}))
        self.assertFalse(checker.update_available("1.0.5", {"version": "1.0.4"}))
        self.assertFalse(checker.update_available("1.0.5", {"version": "1.0.5"}))
        # An untagged image cannot be compared — never claim an update for it.
        self.assertFalse(checker.update_available("unknown", {"version": "1.0.5"}))
        self.assertFalse(checker.update_available("1.0.5", None))

    def test_release_selection_hides_prereleases_when_disabled(self) -> None:
        items = [
            {"tag_name": "v1.1.0-beta.1", "prerelease": True},
            {"tag_name": "v1.0.9", "prerelease": False},
            {"tag_name": "v1.0.8", "prerelease": False, "draft": True},
        ]
        self.assertEqual(checker.select_release(items, True)["version"], "1.1.0-beta.1")
        self.assertEqual(checker.select_release(items, False)["version"], "1.0.9")

    def test_repo_slug_normalization(self) -> None:
        self.assertEqual(
            checker.normalize_repo_slug("https://github.com/foo/bar.git"), "foo/bar"
        )
        self.assertIsNone(checker.normalize_repo_slug("not-a-slug"))

    # ── State endpoint ──────────────────────────────────────────────────────
    def test_state_requires_authentication(self) -> None:
        app.dependency_overrides.pop(get_current_user, None)
        try:
            self.assertEqual(self.client.get("/v1/system/update/state").status_code, 401)
        finally:
            app.dependency_overrides[get_current_user] = self._user_override()

    def test_state_rejects_visitor(self) -> None:
        self._as(self.visitor_id)
        resp = self.client.get("/v1/system/update/state")
        self.assertEqual(resp.status_code, 403, msg=resp.text)

    def _user_override(self):
        def _override():
            db = self.SessionLocal()
            try:
                user = db.query(User).filter(User.id == self._user_id).first()
                if user is not None:
                    db.expunge(user)
                return user
            finally:
                db.close()

        return _override

    def test_state_reports_updater_absent_and_cached_release(self) -> None:
        with patch("app.api.v1.system_update.update_check.read_cache", return_value=CACHED_RELEASE), patch(
            "app.api.v1.system_update.update_agent.probe", return_value=(False, "not_configured")
        ), patch("app.api.v1.system_update.update_agent.resolve_task", return_value=None), patch(
            "app.api.v1.system_update.update_check.resolve_version",
            return_value=("1.0.4-beta.5", "file"),
        ):
            resp = self.client.get("/v1/system/update/state")
        self.assertEqual(resp.status_code, 200, msg=resp.text)
        body = resp.json()
        self.assertEqual(body["current_version"], "1.0.4-beta.5")
        self.assertEqual(body["latest"]["version"], "1.0.5")
        self.assertTrue(body["update_available"])
        self.assertFalse(body["updater_available"])
        self.assertEqual(body["updater_reason"], "not_configured")
        self.assertEqual(body["second_factor"], "password")

    # ── Check endpoint ──────────────────────────────────────────────────────
    def test_check_returns_429_inside_min_interval(self) -> None:
        with patch(
            "app.api.v1.system_update.update_check.refresh",
            return_value={"check_status": checker.STATUS_THROTTLED},
        ), patch(
            "app.api.v1.system_update.update_check.seconds_until_next_check", return_value=90
        ):
            resp = self.client.post("/v1/system/update/check", json={"force": True})
        self.assertEqual(resp.status_code, 429, msg=resp.text)
        self.assertEqual(resp.json()["detail"]["code"], "update_check_throttled")

    def test_check_unreachable_upstream_keeps_previous_release(self) -> None:
        stale = {**CACHED_RELEASE, "check_status": checker.STATUS_UNREACHABLE, "check_error": "boom"}
        with patch("app.api.v1.system_update.update_check.refresh", return_value=stale), patch(
            "app.api.v1.system_update.update_check.read_cache", return_value=stale
        ), patch("app.api.v1.system_update.update_agent.probe", return_value=(False, "not_configured")), patch(
            "app.api.v1.system_update.update_agent.resolve_task", return_value=None
        ):
            resp = self.client.post("/v1/system/update/check", json={"force": True})
        self.assertEqual(resp.status_code, 200, msg=resp.text)
        body = resp.json()
        self.assertEqual(body["check_status"], "unreachable")
        # The point of stale-on-error: the known release is not erased.
        self.assertEqual(body["latest"]["version"], "1.0.5")

    # ── Apply endpoint ──────────────────────────────────────────────────────
    def _apply(self, payload: dict):
        return self.client.post("/v1/system/update/apply", json=payload)

    def test_apply_requires_second_factor(self) -> None:
        resp = self._apply({"action": "apply", "target_version": "1.0.5"})
        self.assertEqual(resp.status_code, 403, msg=resp.text)
        self.assertEqual(resp.json()["detail"]["code"], "second_factor_required")

    def test_apply_rejects_wrong_password(self) -> None:
        resp = self._apply(
            {"action": "apply", "target_version": "1.0.5", "password": "nope"}
        )
        self.assertEqual(resp.status_code, 403, msg=resp.text)
        self.assertEqual(resp.json()["detail"]["code"], "second_factor_invalid")

    def test_apply_rejects_target_that_server_did_not_fetch(self) -> None:
        with patch("app.api.v1.system_update.update_check.read_cache", return_value=CACHED_RELEASE):
            resp = self._apply(
                {"action": "apply", "target_version": "9.9.9", "password": PASSWORD}
            )
        self.assertEqual(resp.status_code, 400, msg=resp.text)
        self.assertEqual(resp.json()["detail"]["code"], "invalid_target")

    def test_apply_rejects_release_without_version(self) -> None:
        with patch(
            "app.api.v1.system_update.update_check.read_cache", return_value={"latest": None}
        ):
            resp = self._apply({"action": "apply", "target_version": "", "password": PASSWORD})
        self.assertEqual(resp.status_code, 400, msg=resp.text)
        self.assertEqual(resp.json()["detail"]["code"], "no_release_info")

    def test_apply_without_updater_conflicts(self) -> None:
        # Right password, valid target, but no privileged updater configured:
        # must be a loud refusal rather than a silent no-op.
        with patch("app.api.v1.system_update.update_check.read_cache", return_value=CACHED_RELEASE):
            resp = self._apply(
                {"action": "apply", "target_version": "1.0.5", "password": PASSWORD}
            )
        self.assertEqual(resp.status_code, 409, msg=resp.text)
        self.assertEqual(resp.json()["detail"]["code"], "updater_not_configured")
        # The single-flight lock must have been released by the failure path.
        self.assertTrue(agent.acquire_lock("upd-after-failure"))
        agent.release_lock()

    def test_apply_when_task_already_running_conflicts(self) -> None:
        with patch("app.api.v1.system_update.update_check.read_cache", return_value=CACHED_RELEASE), patch(
            "app.api.v1.system_update.update_agent.acquire_lock", return_value=False
        ):
            resp = self._apply(
                {"action": "apply", "target_version": "1.0.5", "password": PASSWORD}
            )
        self.assertEqual(resp.status_code, 409, msg=resp.text)
        self.assertEqual(resp.json()["detail"]["code"], "update_in_progress")

    def test_apply_accepts_job_and_writes_audit_log(self) -> None:
        record = {
            "task_id": "upd-20270101-120000-abcdef",
            "action": "apply",
            "target_version": "1.0.5",
            "state": "running",
            "started_at": time.time(),
            "started_by": "Update Partner",
        }
        with patch("app.api.v1.system_update.update_check.read_cache", return_value=CACHED_RELEASE), patch(
            "app.api.v1.system_update.update_agent.start_task", return_value=record
        ):
            resp = self._apply(
                {"action": "apply", "target_version": "1.0.5", "password": PASSWORD}
            )
        self.assertEqual(resp.status_code, 202, msg=resp.text)
        self.assertEqual(resp.json()["task_id"], record["task_id"])
        self.assertEqual(resp.json()["state"], "running")

        db = self.SessionLocal()
        try:
            logs = db.query(AuditLog).filter(AuditLog.action == "system.update.apply").all()
            self.assertTrue(logs, "expected an audit entry for the accepted upgrade")
            self.assertEqual(logs[-1].resource_name, "1.0.5")
        finally:
            db.close()

    def test_redeploy_does_not_require_target_version(self) -> None:
        record = {
            "task_id": "upd-20270101-130000-fedcba",
            "action": "redeploy",
            "target_version": "",
            "state": "running",
            "started_at": time.time(),
            "started_by": "Update Partner",
        }
        with patch("app.api.v1.system_update.update_agent.start_task", return_value=record) as starter:
            resp = self._apply({"action": "redeploy", "password": PASSWORD})
        self.assertEqual(resp.status_code, 202, msg=resp.text)
        self.assertEqual(starter.call_args.kwargs["action"], "redeploy")
        self.assertEqual(starter.call_args.kwargs["target_version"], "")

    def test_apply_blocks_unknown_extra_fields(self) -> None:
        resp = self._apply({"action": "apply", "password": PASSWORD, "command": "id"})
        self.assertEqual(resp.status_code, 422, msg=resp.text)


class UpdateAgentTaskStoreTests(unittest.TestCase):
    """Task/lock bookkeeping must survive the upgrade that restarts the backend."""

    def setUp(self) -> None:
        _purge_state()

    def test_lock_is_single_flight(self) -> None:
        self.assertTrue(agent.acquire_lock("upd-task-one"))
        self.assertFalse(agent.acquire_lock("upd-task-two"))
        # Re-entrant claim by the same task id stays true so a retry is not
        # mistaken for someone else holding the slot.
        self.assertTrue(agent.acquire_lock("upd-task-one"))
        agent.release_lock()
        self.assertTrue(agent.acquire_lock("upd-task-two"))
        agent.release_lock()

    def test_task_record_roundtrip(self) -> None:
        agent.save_task({"task_id": "upd-x", "state": "running", "started_at": time.time()})
        record = agent.get_task_record()
        self.assertIsNotNone(record)
        self.assertEqual(record["task_id"], "upd-x")

    def test_resolve_task_reports_abandoned_after_sidecar_lost_it(self) -> None:
        agent.save_task(
            {
                "task_id": "upd-lost",
                "action": "apply",
                "target_version": "1.0.5",
                "state": "running",
                "started_at": time.time() - agent.TASK_ABANDON_AFTER_SECONDS - 5,
            }
        )
        with patch("app.services.update_agent._from_updater", return_value=None):
            task = agent.resolve_task()
        self.assertIsNotNone(task)
        self.assertEqual(task["state"], agent.STATE_ABORTED)

    def test_resolve_task_marks_success_and_frees_lock(self) -> None:
        agent.acquire_lock("upd-win")
        agent.save_task(
            {
                "task_id": "upd-win",
                "action": "apply",
                "target_version": "1.0.5",
                "state": "running",
                "started_at": time.time(),
            }
        )
        live = {"state": "succeeded", "exit_code": 0, "message": "done", "log_tail": ["a", "b"]}
        with patch("app.services.update_agent._from_updater", return_value=live), patch(
            "app.services.update_check.invalidate_cache"
        ) as invalidated:
            task = agent.resolve_task()
        self.assertEqual(task["state"], agent.STATE_SUCCEEDED)
        self.assertEqual(task["exit_code"], 0)
        self.assertEqual(task["log_tail"], ["a", "b"])
        invalidated.assert_called_once()
        # Lock freed: the next upgrade can be requested immediately.
        self.assertTrue(agent.acquire_lock("upd-next"))
        agent.release_lock()

    def test_updater_probe_reports_unconfigured_without_network(self) -> None:
        with patch("app.services.update_agent.settings.updater_base_url", ""), patch(
            "app.services.update_agent.settings.updater_token", ""
        ):
            self.assertEqual(agent.probe(), (False, "not_configured"))

    def test_start_task_rejects_unsafe_action(self) -> None:
        with patch("app.services.update_agent.settings.updater_base_url", "http://up:1"), patch(
            "app.services.update_agent.settings.updater_token", "t"
        ):
            with self.assertRaises(agent.UpdaterError):
                agent.start_task(
                    task_id="upd-12345678", action="exec", target_version="1.0.5", started_by="x"
                )


if __name__ == "__main__":
    unittest.main()
