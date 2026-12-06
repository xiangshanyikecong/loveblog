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

import asyncio
import inspect
import io
import json
import tempfile
import unittest
import zipfile
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

from fastapi import HTTPException, Response, UploadFile
from pydantic import ValidationError
from sqlalchemy import create_engine, event as sqlalchemy_event
from sqlalchemy.orm import Session, sessionmaker

from app.api.deps import get_current_user
from app.api.v1.albums import create_album, patch_album, update_album
from app.api.v1.audit_logs import list_audit_logs
from app.api.v1.articles import (
    create_article,
    delete_article,
    patch_article,
    rollback_article_version,
    update_article,
)
from app.api.v1.auth import bootstrap_register, login, register, update_partner, update_visitor
from app.api.v1.cottage_plans import complete_plan, create_plan, list_plans
from app.api.v1.cottage_questions import answer_question, create_question, get_today_question
from app.api.v1.cottage_reminders import create_reminder, list_reminders, mark_reminder_done
from app.api.v1.cottage_reports import monthly_report
from app.api.v1.dashboard import get_dashboard
from app.api.v1.messages import create_message, delete_message, list_messages
from app.api.v1.recycle_bin import permanently_delete_item
from app.api.v1.search import search_content
from app.api.v1.settings import update_settings
from app.api.v1.timeline import create_comment, get_moment, list_memories, list_moments
from app.api.v1.uploads import _collect_referenced_upload_paths
from app.core.config import settings
from app.core.security import create_access_token, get_password_hash
from app.core.startup_checks import (
    has_insecure_jwt_secret,
    validate_schema_contracts,
    validate_startup_configuration,
)
from app.db.base import Base
from app.models.album import Album
from app.models.article import Article, ArticleBlock, ArticleStatus
from app.models.audit_log import AuditLog
from app.models.comment import Comment, CommentTargetType
from app.models.content_version import ContentVersion
from app.models.content_visibility import ContentVisibility
from app.models.cottage_plan import CottagePlan
from app.models.cottage_reminder import CottageReminder
from app.models.daily_question import DailyQuestion, DailyQuestionAnswer
from app.models.event import Event, Visibility
from app.models.message import Message
from app.models.moment import Moment, Visibility as MomentVisibility
from app.models.notification import Notification
from app.models.site_setting import SiteSetting
from app.models.upload_reference import UploadReference
from app.models.user import User, UserRole
from app.schemas.album import AlbumCreateRequest, AlbumPatchRequest
from app.schemas.article import (
    ArticleBlockCreateRequest,
    ArticleCreateRequest,
    ArticlePatchRequest,
)
from app.schemas.comment import CommentCreateRequest
from app.schemas.cottage_plan import CottagePlanCreateRequest, PlanChecklistItem
from app.schemas.cottage_reminder import CottageReminderCreateRequest
from app.schemas.daily_question import DailyQuestionAnswerRequest, DailyQuestionCreateRequest
from app.schemas.auth import (
    BootstrapRegisterRequest,
    LoginRequest,
    PartnerRegisterRequest,
    UpdatePartnerRequest,
    UpdateVisitorRequest,
)
from app.schemas.event import EventPatchRequest
from app.schemas.message import MessageCreateRequest
from app.schemas.site_setting import SiteSettingUpdateRequest
from app.services.security import check_session_version
from app.services.upload_references import (
    can_access_upload_reference,
    sync_site_setting_upload_references,
)
from app.services.notifications import create_due_cottage_reminders
from app.services.versioning import apply_article_snapshot, list_content_versions, version_to_response
from app.services.visibility_policy import VisibilityLevel, VisibilityPolicy
from starlette.requests import Request

from app.api.v1 import auth as _auth_module
from app.api.v1 import export as _export_module
from app.api.v1.export import restore_backup

# Rate limiting is an integration concern wired to the live app; disable it so
# the login endpoint can be exercised as a plain function in these unit tests
# (slowapi's decorator otherwise demands a fully app-bound Request).
_auth_module.limiter.enabled = False


def _make_request(headers: dict | None = None) -> Request:
    """Build a minimal Starlette Request for unit-testing the login endpoint.

    ``login`` now derives the cookie ``Secure`` flag from the request transport
    (``X-Forwarded-Proto`` / scheme), so it needs a real Request object.
    """
    raw_headers = [
        (key.lower().encode("latin-1"), value.encode("latin-1"))
        for key, value in (headers or {}).items()
    ]
    return Request(
        {
            "type": "http",
            "method": "POST",
            "path": "/api/v1/auth/login",
            "headers": raw_headers,
            "scheme": "http",
            "server": ("testserver", 80),
            "query_string": b"",
        }
    )


class DatabaseTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self.engine = create_engine("sqlite:///:memory:", connect_args={"check_same_thread": False})
        Base.metadata.create_all(bind=self.engine)
        self.SessionLocal = sessionmaker(bind=self.engine, autoflush=False, autocommit=False, class_=Session)
        self.db = self.SessionLocal()

    def tearDown(self) -> None:
        self.db.close()
        self.engine.dispose()

    def create_user(self, *, username: str, role: UserRole, nickname: str) -> User:
        user = User(
            username=username,
            nickname=nickname,
            role=role,
            password_hash=get_password_hash("abc12345"),
        )
        self.db.add(user)
        self.db.commit()
        self.db.refresh(user)
        return user


class SchemaRegressionTests(unittest.TestCase):
    def test_event_patch_request_date_annotation_is_stable(self) -> None:
        payload = EventPatchRequest.model_validate({"date": "2026-01-01"})
        self.assertEqual(payload.date, date(2026, 1, 1))

    def test_update_partner_request_normalizes_username(self) -> None:
        payload = UpdatePartnerRequest.model_validate({"username": "  New_Name  "})
        self.assertEqual(payload.username, "new_name")

    def test_update_partner_request_rejects_weak_password(self) -> None:
        with self.assertRaises(ValidationError):
            UpdatePartnerRequest.model_validate({"password": "abcdefgh"})

    def test_partner_register_rejects_visitor_role(self) -> None:
        with self.assertRaises(ValidationError):
            PartnerRegisterRequest.model_validate(
                {
                    "username": "visitor_demo",
                    "password": "abc12345",
                    "nickname": "Visitor",
                    "role": UserRole.visitor.value,
                }
            )

    def test_message_create_request_rejects_visitor_name(self) -> None:
        with self.assertRaises(ValidationError):
            MessageCreateRequest.model_validate({"content": "hello", "visitor_name": "anonymous"})

    def test_moment_media_urls_accept_server_relative_upload_paths(self) -> None:
        # Regression: /v1/uploads/timeline returns server-relative "/uploads/..."
        # paths which the frontend posts straight back as media_urls. The
        # validator must accept them (mirroring audio_url), otherwise posting a
        # timeline photo or "save to timeline" from the shared canvas 422s.
        from app.schemas.moment import MomentCreateRequest

        payload = MomentCreateRequest.model_validate(
            {"content": "pic", "media_urls": ["/uploads/timeline/x.jpg"]}
        )
        self.assertEqual(payload.media_urls, ["/uploads/timeline/x.jpg"])

    def test_moment_media_urls_still_reject_non_upload_garbage(self) -> None:
        from app.schemas.moment import MomentCreateRequest

        with self.assertRaises(ValidationError):
            MomentCreateRequest.model_validate(
                {"content": "x", "media_urls": ["javascript:alert(1)"]}
            )


class StartupSelfCheckTests(unittest.TestCase):
    # A secret that satisfies the production entropy floor (>= 32 chars) and is
    # not a known/published value, plus a distinct cookie vault key.
    STRONG_SECRET = "prod-grade-secret-" + "a" * 24
    VAULT_KEY = "prod-grade-vault-" + "b" * 24

    def test_default_jwt_secret_is_rejected_in_development(self) -> None:
        with self.assertRaises(RuntimeError):
            validate_startup_configuration(
                app_env="development",
                partner_count=0,
                bootstrap_setup_token="",
                jwt_secret_key="change-this-secret-before-production",
            )

    def test_published_dev_secret_allowed_in_development(self) -> None:
        # The committed dev-compose secret is fine for local dev...
        validate_startup_configuration(
            app_env="development",
            partner_count=0,
            bootstrap_setup_token="",
            jwt_secret_key="love-journal-local-dev-secret-not-for-production",
        )

    def test_published_dev_secret_rejected_in_production(self) -> None:
        # ...but must be rejected in production (it is public in the repo).
        with self.assertRaises(RuntimeError):
            validate_startup_configuration(
                app_env="production",
                partner_count=1,
                bootstrap_setup_token="",
                jwt_secret_key="love-journal-local-dev-secret-not-for-production",
                cookie_vault_key=self.VAULT_KEY,
            )

    def test_short_secret_rejected_in_production(self) -> None:
        with self.assertRaises(RuntimeError):
            validate_startup_configuration(
                app_env="production",
                partner_count=1,
                bootstrap_setup_token="",
                jwt_secret_key="too-short",
                cookie_vault_key=self.VAULT_KEY,
            )

    def test_production_requires_cookie_vault_key(self) -> None:
        with self.assertRaises(RuntimeError):
            validate_startup_configuration(
                app_env="production",
                partner_count=1,
                bootstrap_setup_token="",
                jwt_secret_key=self.STRONG_SECRET,
                cookie_vault_key="",
            )

    def test_production_rejects_shared_cookie_vault_key(self) -> None:
        with self.assertRaises(RuntimeError):
            validate_startup_configuration(
                app_env="production",
                partner_count=1,
                bootstrap_setup_token="",
                jwt_secret_key=self.STRONG_SECRET,
                cookie_vault_key=self.STRONG_SECRET,
            )

    def test_production_requires_partner_or_bootstrap_token(self) -> None:
        with self.assertRaises(RuntimeError):
            validate_startup_configuration(
                app_env="production",
                partner_count=0,
                bootstrap_setup_token="",
                jwt_secret_key=self.STRONG_SECRET,
                cookie_vault_key=self.VAULT_KEY,
            )

    def test_development_allows_empty_partner_state(self) -> None:
        validate_startup_configuration(
            app_env="development",
            partner_count=0,
            bootstrap_setup_token="",
            jwt_secret_key="test-secret",
        )

    def test_production_allows_bootstrap_with_token(self) -> None:
        validate_startup_configuration(
            app_env="production",
            partner_count=0,
            bootstrap_setup_token="setup-secret",
            jwt_secret_key=self.STRONG_SECRET,
            cookie_vault_key=self.VAULT_KEY,
        )

    def test_valid_production_config_with_partner_passes(self) -> None:
        validate_startup_configuration(
            app_env="production",
            partner_count=1,
            bootstrap_setup_token="",
            jwt_secret_key=self.STRONG_SECRET,
            cookie_vault_key=self.VAULT_KEY,
        )

    def test_has_insecure_jwt_secret_helper(self) -> None:
        self.assertTrue(has_insecure_jwt_secret(""))
        self.assertTrue(has_insecure_jwt_secret("change-this-secret-before-production"))
        # Published dev secret: acceptable in dev, rejected in production.
        self.assertFalse(
            has_insecure_jwt_secret("love-journal-local-dev-secret-not-for-production")
        )
        self.assertTrue(
            has_insecure_jwt_secret(
                "love-journal-local-dev-secret-not-for-production", production_like=True
            )
        )
        # Short secret: acceptable in dev, rejected in production.
        self.assertFalse(has_insecure_jwt_secret("short"))
        self.assertTrue(has_insecure_jwt_secret("short", production_like=True))
        # Strong secret: acceptable everywhere.
        self.assertFalse(has_insecure_jwt_secret(self.STRONG_SECRET, production_like=True))

    def test_schema_contracts_check(self) -> None:
        validate_schema_contracts()


class SessionSecurityRegressionTests(DatabaseTestCase):
    def test_session_version_requires_exact_match(self) -> None:
        user = self.create_user(username="session_admin", role=UserRole.partner_a, nickname="Session Admin")
        user.session_version = 5
        self.db.commit()
        self.db.refresh(user)

        self.assertFalse(check_session_version(user, None))
        self.assertFalse(check_session_version(user, 4))
        self.assertTrue(check_session_version(user, 5))
        self.assertFalse(check_session_version(user, 6))


class AuthFlowRegressionTests(DatabaseTestCase):
    def setUp(self) -> None:
        super().setUp()
        self.original_bootstrap_token = settings.bootstrap_setup_token

    def tearDown(self) -> None:
        settings.bootstrap_setup_token = self.original_bootstrap_token
        super().tearDown()

    def test_bootstrap_register_creates_first_partner_only_once(self) -> None:
        settings.bootstrap_setup_token = "setup-secret"
        payload = BootstrapRegisterRequest(
            username="first_partner",
            password="abc12345",
            nickname="First Partner",
            role=UserRole.partner_a,
        )

        created = bootstrap_register(payload=payload, db=self.db, bootstrap_token="setup-secret")
        self.assertEqual(created.role, UserRole.partner_a)

        with self.assertRaises(HTTPException) as ctx:
            bootstrap_register(
                payload=BootstrapRegisterRequest(
                    username="second_partner",
                    password="abc12345",
                    nickname="Second Partner",
                    role=UserRole.partner_b,
                ),
                db=self.db,
                bootstrap_token="setup-secret",
            )
        self.assertEqual(ctx.exception.status_code, 409)

    def test_bootstrap_register_rejects_invalid_token(self) -> None:
        settings.bootstrap_setup_token = "setup-secret"
        with self.assertRaises(HTTPException) as ctx:
            bootstrap_register(
                payload=BootstrapRegisterRequest(
                    username="first_partner",
                    password="abc12345",
                    nickname="First Partner",
                    role=UserRole.partner_a,
                ),
                db=self.db,
                bootstrap_token="wrong-token",
            )
        self.assertEqual(ctx.exception.status_code, 401)

    def test_bootstrap_register_requires_configured_token(self) -> None:
        settings.bootstrap_setup_token = ""
        with self.assertRaises(HTTPException) as ctx:
            bootstrap_register(
                payload=BootstrapRegisterRequest(
                    username="first_partner",
                    password="abc12345",
                    nickname="First Partner",
                    role=UserRole.partner_a,
                ),
                db=self.db,
                bootstrap_token="setup-secret",
            )
        self.assertEqual(ctx.exception.status_code, 403)

    def test_partner_can_create_missing_partner_without_open_registration(self) -> None:
        # Regression: a fresh production deployment ends bootstrap with only
        # PartnerA and `allow_registration` at its default (False). The signed-in
        # partner must still be able to create the second partner account —
        # otherwise the couple app is permanently stuck with a single account.
        current_user = self.create_user(username="admin_user", role=UserRole.partner_a, nickname="Admin")
        self.assertIsNone(self.db.query(SiteSetting).filter(SiteSetting.id == 1).first())

        created = register(
            payload=PartnerRegisterRequest(
                username="partner_b_user",
                password="abc12345",
                nickname="Partner B",
                role=UserRole.partner_b,
            ),
            db=self.db,
            current_user=current_user,
        )
        self.assertEqual(created.role, UserRole.partner_b)

        # The partner slot is unique: a second PartnerB is rejected.
        with self.assertRaises(HTTPException) as ctx:
            register(
                payload=PartnerRegisterRequest(
                    username="partner_b_dup",
                    password="abc12345",
                    nickname="Partner B Dup",
                    role=UserRole.partner_b,
                ),
                db=self.db,
                current_user=current_user,
            )
        self.assertEqual(ctx.exception.status_code, 409)

    def test_banned_visitor_cannot_login_or_reuse_existing_token(self) -> None:
        visitor = self.create_user(username="banned_guest", role=UserRole.visitor, nickname="Banned Guest")
        visitor.is_banned = True
        visitor.permission_status = "banned"
        self.db.commit()
        self.db.refresh(visitor)

        with self.assertRaises(HTTPException) as login_ctx:
            login(
                request=_make_request(),
                payload=LoginRequest(username="banned_guest", password="abc12345"),
                response=Response(),
                db=self.db,
            )
        self.assertEqual(login_ctx.exception.status_code, 403)

        token = create_access_token(visitor.uid, session_version=visitor.session_version)
        with self.assertRaises(HTTPException) as auth_ctx:
            # get_current_user 现在先过一遍离线队列归属校验，需要真实 Request。
            # 这里不带 X-Offline-Owner 头，校验直通，断言的仍是封号账号返回 401。
            get_current_user(request=_make_request(), db=self.db, token=token)
        self.assertEqual(auth_ctx.exception.status_code, 401)

    def test_update_visitor_keeps_ban_flags_in_sync(self) -> None:
        partner = self.create_user(username="visitor_admin", role=UserRole.partner_a, nickname="Visitor Admin")
        visitor = self.create_user(username="visitor_sync", role=UserRole.visitor, nickname="Visitor Sync")

        updated = update_visitor(
            uid=visitor.uid,
            payload=UpdateVisitorRequest(is_banned=True),
            db=self.db,
            current_user=partner,
        )
        self.assertTrue(updated.is_banned)
        self.assertEqual(updated.permission_status, "banned")

        updated = update_visitor(
            uid=visitor.uid,
            payload=UpdateVisitorRequest(is_banned=False),
            db=self.db,
            current_user=partner,
        )
        self.assertFalse(updated.is_banned)
        self.assertEqual(updated.permission_status, "active")

        updated = update_visitor(
            uid=visitor.uid,
            payload=UpdateVisitorRequest(permission_status="limited"),
            db=self.db,
            current_user=partner,
        )
        self.assertFalse(updated.is_banned)
        self.assertEqual(updated.permission_status, "limited")


class AuditLogRegressionTests(DatabaseTestCase):
    def test_login_success_and_failure_are_audited(self) -> None:
        self.create_user(username="audit_login", role=UserRole.partner_a, nickname="Audit Login")

        token = login(
            request=_make_request(),
            payload=LoginRequest(username="audit_login", password="abc12345"),
            response=Response(),
            db=self.db,
        )
        self.assertTrue(token.access_token)

        with self.assertRaises(HTTPException):
            login(
                request=_make_request(),
                payload=LoginRequest(username="audit_login", password="bad-password"),
                response=Response(),
                db=self.db,
            )

        logs = (
            self.db.query(AuditLog)
            .filter(AuditLog.action == "auth.login")
            .order_by(AuditLog.id.asc())
            .all()
        )
        self.assertEqual([item.result for item in logs], ["success", "failure"])
        self.assertEqual(logs[0].actor_username, "audit_login")
        self.assertEqual(logs[1].actor_username, "audit_login")

    def test_article_create_and_delete_are_audited(self) -> None:
        current_user = self.create_user(username="audit_author", role=UserRole.partner_a, nickname="Audit Author")

        article = create_article(
            payload=ArticleCreateRequest(
                title="Audited Article",
                status=ArticleStatus.published,
                is_encrypted=False,
            ),
            db=self.db,
            current_user=current_user,
        )
        delete_article(aid=article.aid, db=self.db, current_user=current_user)

        logs = (
            self.db.query(AuditLog)
            .filter(AuditLog.resource_type == "article")
            .order_by(AuditLog.id.asc())
            .all()
        )
        self.assertEqual([item.action for item in logs], ["article.create", "article.delete"])
        self.assertEqual(logs[0].resource_name, "Audited Article")
        self.assertEqual(logs[0].detail["status"], ArticleStatus.published.value)

    def test_partner_and_settings_updates_are_audited_and_filterable(self) -> None:
        current_user = self.create_user(username="audit_admin", role=UserRole.partner_a, nickname="Audit Admin")
        target_user = self.create_user(username="audit_partner", role=UserRole.partner_b, nickname="Audit Partner")

        update_partner(
            uid=target_user.uid,
            payload=UpdatePartnerRequest(nickname="Updated Partner", password="abc123456"),
            db=self.db,
            current_user=current_user,
        )
        update_settings(
            payload=SiteSettingUpdateRequest(site_name="Audited Site"),
            db=self.db,
            current_user=current_user,
        )

        filtered = list_audit_logs(
            action="account.update_partner",
            db=self.db,
            current_user=current_user,
        )
        self.assertEqual(filtered.total, 1)
        self.assertEqual(filtered.items[0].resource_id, target_user.uid)
        self.assertEqual(set(filtered.items[0].detail["changed_fields"]), {"nickname", "password"})

        settings_log = self.db.query(AuditLog).filter(AuditLog.action == "settings.update").one()
        self.assertEqual(settings_log.detail["changed_fields"], ["site_name"])

    def test_list_audit_logs_repairs_utf8_mojibake_strings(self) -> None:
        def _mojibake(value: str) -> str:
            return value.encode("utf-8").decode("latin-1")

        current_user = self.create_user(
            username="audit_cn_admin",
            role=UserRole.partner_a,
            nickname="Admin",
        )
        broken_nickname = _mojibake("测试管理员")
        broken_resource_name = _mojibake("安全配置")
        broken_detail_message = _mojibake("中文详情")

        log = AuditLog(
            action="settings.update",
            result="success",
            actor_id=current_user.id,
            actor_uid=current_user.uid,
            actor_username=current_user.username,
            actor_nickname=broken_nickname,
            resource_type="site_settings",
            resource_name=broken_resource_name,
            detail_json=json.dumps({"message": broken_detail_message}, ensure_ascii=False),
        )
        self.db.add(log)
        self.db.commit()
        self.db.refresh(log)

        response = list_audit_logs(db=self.db, current_user=current_user)
        target_item = next(item for item in response.items if item.log_id == log.log_id)

        self.assertEqual(target_item.actor_nickname, "测试管理员")
        self.assertEqual(target_item.resource_name, "安全配置")
        self.assertEqual(target_item.detail["message"], "中文详情")


class DashboardVisibilityRegressionTests(DatabaseTestCase):
    def setUp(self) -> None:
        super().setUp()
        self._clear_dashboard_cache()

    def tearDown(self) -> None:
        # 防止本类写入的缓存泄漏给后续测试（缓存后端是真 Redis 时）。
        self._clear_dashboard_cache()
        super().tearDown()

    @staticmethod
    def _clear_dashboard_cache() -> None:
        try:
            from app.db.redis import get_redis

            client = get_redis()
            # 覆盖所有版本命名空间：缓存键升版后只清 v1 会让本测试读到上一轮
            # 运行留下的 v2 快照（空 dashboard），断言随之失败。
            keys = list(client.scan_iter("dashboard:*"))
            if keys:
                client.delete(*keys)
        except Exception:
            pass  # 无 Redis 的测试环境本来就不缓存

    def test_public_dashboard_filters_before_limit(self) -> None:
        creator = self.create_user(username="owner_user", role=UserRole.partner_a, nickname="Owner")

        for day in range(1, 7):
            self.db.add(
                Event(
                    creator_id=creator.id,
                    title=f"private-event-{day}",
                    date=date(2026, 1, day),
                    visibility=Visibility.encrypted,
                )
            )
        self.db.add(
            Event(
                creator_id=creator.id,
                title="public-event",
                date=date(2026, 12, 31),
                visibility=Visibility.public,
            )
        )

        base_time = datetime(2026, 1, 1, tzinfo=timezone.utc)
        self.db.add(
            Article(
                author_id=creator.id,
                title="public-article",
                status=ArticleStatus.published,
                is_encrypted=False,
                created_at=base_time,
            )
        )
        for index in range(6):
            self.db.add(
                Article(
                    author_id=creator.id,
                    title=f"private-article-{index}",
                    status=ArticleStatus.published,
                    is_encrypted=True,
                    created_at=base_time + timedelta(days=index + 1),
                )
            )

        self.db.add(
            Album(
                author_id=creator.id,
                title="public-album",
                is_public=True,
                is_encrypted=False,
                created_at=base_time,
            )
        )
        for index in range(6):
            self.db.add(
                Album(
                    author_id=creator.id,
                    title=f"private-album-{index}",
                    is_public=True,
                    is_encrypted=True,
                    created_at=base_time + timedelta(days=index + 1),
                )
            )

        self.db.commit()

        dashboard = get_dashboard(db=self.db, current_user=None)

        self.assertEqual(dashboard.stats.event_count, 1)
        self.assertEqual(len(dashboard.recent_events), 1)
        self.assertEqual(dashboard.recent_events[0].title, "public-event")

        self.assertEqual(dashboard.stats.article_count, 1)
        self.assertEqual(len(dashboard.latest_articles), 1)
        self.assertEqual(dashboard.latest_articles[0].title, "public-article")

        self.assertEqual(dashboard.stats.album_count, 1)
        self.assertEqual(len(dashboard.latest_albums), 1)
        self.assertEqual(dashboard.latest_albums[0].title, "public-album")

    def test_visitor_dashboard_is_never_cached_as_anon(self) -> None:
        # 回归：dashboard 缓存键只有 partner/anon 两档时，登录访客的响应
        # （多出 guest_viewable 内容与本人私密文章）会被写进 anon 键，
        # 匿名用户在 TTL 内直接读到越权内容。访客响应必须完全不走缓存。
        owner = self.create_user(username="dash_owner", role=UserRole.partner_a, nickname="Owner")
        visitor = self.create_user(username="dash_visitor", role=UserRole.visitor, nickname="Visitor")

        base_time = datetime(2026, 1, 1, tzinfo=timezone.utc)
        self.db.add(
            Article(
                author_id=owner.id,
                title="world-public",
                status=ArticleStatus.published,
                is_encrypted=False,
                visibility=ContentVisibility.public,
                created_at=base_time,
            )
        )
        self.db.add(
            Article(
                author_id=owner.id,
                title="guest-viewable",
                status=ArticleStatus.published,
                is_encrypted=False,
                visibility=ContentVisibility.guest_viewable,
                created_at=base_time,
            )
        )
        self.db.add(
            Article(
                author_id=visitor.id,
                title="visitor-private",
                status=ArticleStatus.published,
                is_encrypted=False,
                visibility=ContentVisibility.private,
                created_at=base_time + timedelta(days=1),
            )
        )
        self.db.commit()

        cache_store: dict = {}
        with mock.patch(
            "app.api.v1.dashboard.cache_get_json",
            side_effect=lambda key: cache_store.get(key),
        ), mock.patch(
            "app.api.v1.dashboard.cache_set_json",
            side_effect=lambda key, value, ttl_seconds: cache_store.setdefault(key, value),
        ):
            # 访客先请求——旧实现会在这里污染 anon 缓存键。
            visitor_dashboard = get_dashboard(db=self.db, current_user=visitor)
            visitor_titles = {article.title for article in visitor_dashboard.latest_articles}
            self.assertIn("guest-viewable", visitor_titles)
            self.assertIn("visitor-private", visitor_titles)

            # 匿名紧随其后：只能看到公开内容，访客档内容不得经缓存泄漏。
            anon_dashboard = get_dashboard(db=self.db, current_user=None)
            anon_titles = {article.title for article in anon_dashboard.latest_articles}
            self.assertEqual(anon_titles, {"world-public"})

            # 只有匿名响应允许进缓存；任何登录态（访客/伴侣）都不得写入，
            # 否则会把该账号的私密条目发给同一 key 的其他人。
            self.assertIn("dashboard:v2:anon", cache_store)
            self.assertEqual(
                [k for k in cache_store if "partner" in k],
                [],
                msg="partner 响应按账号私有，绝不能共享缓存键",
            )
            self.assertFalse(
                any(k.startswith("dashboard:v1") for k in cache_store),
                msg="v1 旧键可能存有历史访客数据，不得再写入",
            )

    def test_partner_dashboards_are_not_shared_through_cache(self) -> None:
        """两个伴侣各自有私密草稿，dashboard 响应绝不能经共享缓存键互串。

        `article_query_filter` 的 draft_filters 允许 partner 看到
        `partner_can_edit` 的对方草稿，且各人还能看到自己的 private 文章，
        所以 partner A 与 partner B 的响应内容不同。旧实现把两者都写进
        `dashboard:v1:partner`，B 会读到 A 的私密标题。
        """
        partner_a = self.create_user(username="dash_pa", role=UserRole.partner_a, nickname="A")
        partner_b = self.create_user(username="dash_pb", role=UserRole.partner_b, nickname="B")

        base_time = datetime(2026, 1, 1, tzinfo=timezone.utc)
        self.db.add(
            Article(
                author_id=partner_a.id,
                title="a-private",
                status=ArticleStatus.published,
                is_encrypted=False,
                visibility=ContentVisibility.private,
                created_at=base_time,
            )
        )
        self.db.add(
            Article(
                author_id=partner_b.id,
                title="b-private",
                status=ArticleStatus.published,
                is_encrypted=False,
                visibility=ContentVisibility.private,
                created_at=base_time + timedelta(days=1),
            )
        )
        self.db.commit()

        cache_store: dict = {}
        with mock.patch(
            "app.api.v1.dashboard.cache_get_json",
            side_effect=lambda key: cache_store.get(key),
        ), mock.patch(
            "app.api.v1.dashboard.cache_set_json",
            side_effect=lambda key, value, ttl_seconds: cache_store.setdefault(key, value),
        ):
            a_titles = {a.title for a in get_dashboard(db=self.db, current_user=partner_a).latest_articles}
            b_titles = {b.title for b in get_dashboard(db=self.db, current_user=partner_b).latest_articles}

        self.assertIn("a-private", a_titles)
        self.assertNotIn("b-private", a_titles, msg="A 不得看到 B 的私密文章")
        self.assertIn("b-private", b_titles)
        self.assertNotIn("a-private", b_titles, msg="B 不得看到 A 的私密文章")
        # 两个伴侣的响应都不该写入任何共享键。
        self.assertEqual([k for k in cache_store if "partner" in k], [])

    def test_dashboard_survives_existing_messages(self) -> None:
        # 回归：MessageResponse 增加 required updated_at（离线同步游标）时，
        # dashboard 的最近留言构建器漏传该字段——只要存在一条留言，
        # GET /v1/dashboard 就 500。此处复刻该场景。
        owner = self.create_user(username="dash_msg_owner", role=UserRole.partner_a, nickname="Owner")
        self.db.add(
            Message(
                content="存在即可触发的留言",
                is_public=True,
                author_id=owner.id,
            )
        )
        self.db.commit()

        # 直连真实缓存会读到其他测试/冒烟留下的 dashboard:v1:anon 快照，
        # 这里把缓存旁路掉，只验证构建逻辑本身。
        with mock.patch("app.api.v1.dashboard.cache_get_json", side_effect=lambda key: None), mock.patch(
            "app.api.v1.dashboard.cache_set_json", side_effect=lambda key, value, ttl_seconds: None
        ):
            dashboard = get_dashboard(db=self.db, current_user=None)
        self.assertEqual(dashboard.latest_messages[0].content, "存在即可触发的留言")


class RestoreUploadsWhitelistTests(DatabaseTestCase):
    def test_allowlist_covers_every_upload_produced_extension(self) -> None:
        """白名单必须覆盖所有上传端点可能产出的扩展名，否则恢复会丢媒体。

        回归：白名单最初漏了 .aac（音频，audio/x-aac）与 .mkv（一起看，
        video/x-matroska）。备份里含这两类文件时恢复端拒绝落盘，但数据导入
        仍保留其数据库引用，恢复后媒体 URL 一律 404。
        """
        from app.api.v1.cottage_watch import VIDEO_CONTENT_TYPE_MAP as WATCH_VIDEO_MAP
        from app.api.v1.export import RESTORABLE_UPLOAD_EXTENSIONS
        from app.api.v1.uploads import AUDIO_CONTENT_TYPE_MAP, VIDEO_CONTENT_TYPE_MAP
        from app.core.media import _EXT_MAP

        produced: set[str] = set(_EXT_MAP.values())
        for mapping in (VIDEO_CONTENT_TYPE_MAP, AUDIO_CONTENT_TYPE_MAP, WATCH_VIDEO_MAP):
            produced.update(mapping.values())
        produced.add(".enc")  # E2EE 聊天密文

        missing = produced - set(RESTORABLE_UPLOAD_EXTENSIONS)
        self.assertEqual(
            sorted(missing), [], msg=f"恢复白名单缺少上传端会产出的扩展名：{sorted(missing)}"
        )

    def test_article_ref_rows_dedupe_repeated_upload(self) -> None:
        """同一张图被多个 block 引用时，引用行必须去重。

        `uq_upload_reference_target` 约束 (file_path, content_kind, content_id,
        slot)，两个 block 用同一个 /uploads 路径会生成两条完全相同的行，
        整批同步抛 IntegrityError。首次创建时只是同步失败；幂等重放也走
        这条路径后，每次重放都会失败，离线队列重试 8 次后判死信。
        """
        from app.models.article import Article, ArticleBlock
        from app.models.upload_reference import UploadReference
        from app.services.upload_references import sync_article_upload_references

        author = self.create_user(username="dedupe_author", role=UserRole.partner_a, nickname="A")
        article = Article(
            author_id=author.id,
            title="同一张图出现两次",
            status=ArticleStatus.published,
            is_encrypted=False,
            visibility=ContentVisibility.public,
        )
        self.db.add(article)
        self.db.flush()
        same = '<img src="/uploads/same.jpg">'
        self.db.add_all([
            ArticleBlock(article_id=article.id, author_id=author.id, block_type="Paragraph",
                         content=same, sort_order=0),
            ArticleBlock(article_id=article.id, author_id=author.id, block_type="Paragraph",
                         content=same, sort_order=1),
        ])
        self.db.commit()
        self.db.refresh(article)

        # 不应抛 IntegrityError。
        sync_article_upload_references(self.db, article)
        self.db.commit()

        rows = (
            self.db.query(UploadReference)
            .filter(UploadReference.content_kind == "article", UploadReference.content_id == article.id)
            .all()
        )
        self.assertEqual(len(rows), 1, msg="重复的同一文件应只保留一条引用")

    def test_restore_skips_disallowed_upload_extensions(self) -> None:
        # 回归：恢复路径曾把 ZIP 内 uploads/ 树原样拷贝，零扩展名校验——
        # 被篡改的备份可以植入 /uploads/x.html，借 FileResponse 的
        # Content-Type 猜测与全局 CSP 形成 same-origin 存储型 XSS。
        partner = self.create_user(username="restore_partner", role=UserRole.partner_a, nickname="Partner")

        zip_buffer = io.BytesIO()
        with zipfile.ZipFile(zip_buffer, "w", zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("data.json", json.dumps({"meta": {"schema_version": "v6"}}))
            zf.writestr("uploads/ok.jpg", b"\xff\xd8\xff\xe0fake-jpeg-bytes")
            zf.writestr("uploads/evil.html", b"<script>alert('xss')</script>")
            zf.writestr("uploads/plain.txt", b"boring")

        upload = UploadFile(file=io.BytesIO(zip_buffer.getvalue()), filename="backup.zip")

        with tempfile.TemporaryDirectory() as tmp:
            uploads_root = Path(tmp) / "uploads"
            with mock.patch.object(_export_module, "UPLOADS_ROOT", uploads_root), mock.patch.object(
                _export_module, "_append_history", lambda record: None
            ):
                response = asyncio.run(restore_backup(file=upload, db=self.db, current_user=partner))

            self.assertTrue((uploads_root / "ok.jpg").is_file())
            self.assertFalse((uploads_root / "evil.html").exists())
            self.assertFalse((uploads_root / "plain.txt").exists())
            self.assertTrue(response["restored_uploads"])
            # 被拒数量必须回传给运维：否则界面只说"完成"，用户不知道媒体缺失。
            self.assertEqual(response["rejected_uploads"], 2, msg="evil.html 与 plain.txt 都应计入")
            self.assertIn("2 个文件", response["message"])


class MessagePolicyRegressionTests(DatabaseTestCase):
    def test_create_message_signature_requires_authenticated_user(self) -> None:
        current_user_param = inspect.signature(create_message).parameters["current_user"]
        self.assertEqual(current_user_param.annotation, User)


class SearchRegressionTests(DatabaseTestCase):
    def test_search_filters_by_visibility_keyword_tags_and_date(self) -> None:
        partner = self.create_user(username="search_partner", role=UserRole.partner_a, nickname="Search Partner")

        public_article = Article(
            author_id=partner.id,
            title="Beach Letter",
            excerpt="A public summer note",
            status=ArticleStatus.published,
            is_encrypted=False,
            tags=["travel", "summer"],
            created_at=datetime(2026, 5, 1, tzinfo=timezone.utc),
        )
        encrypted_article = Article(
            author_id=partner.id,
            title="Secret Beach Letter",
            excerpt="Hidden",
            status=ArticleStatus.published,
            is_encrypted=True,
            tags=["travel", "secret"],
            created_at=datetime(2026, 5, 2, tzinfo=timezone.utc),
        )
        public_album = Album(
            author_id=partner.id,
            title="Beach Album",
            description="Photos from the shore",
            is_public=True,
            is_encrypted=False,
            tags=["travel"],
            created_at=datetime(2026, 5, 3, tzinfo=timezone.utc),
        )
        event = Event(
            creator_id=partner.id,
            title="Anniversary Picnic",
            date=date(2026, 5, 4),
            visibility=Visibility.public,
            tags=["anniversary"],
        )
        private_event = Event(
            creator_id=partner.id,
            title="Private Anniversary",
            date=date(2026, 5, 5),
            visibility=Visibility.encrypted,
            tags=["anniversary", "secret"],
        )
        moment = Moment(
            author_id=partner.id,
            content="Beach timeline memory",
            media_urls=[],
            visibility=MomentVisibility.public,
            tags=["travel"],
            timestamp=datetime(2026, 5, 6, tzinfo=timezone.utc),
        )
        message = Message(
            author_id=partner.id,
            content="Beach message",
            is_public=True,
            tags=["travel"],
            created_at=datetime(2026, 5, 7, tzinfo=timezone.utc),
        )
        self.db.add_all([public_article, encrypted_article, public_album, event, private_event, moment, message])
        self.db.flush()
        self.db.add(
            ArticleBlock(
                article_id=public_article.id,
                author_id=partner.id,
                content="The searchable block talks about shells.",
            )
        )
        self.db.commit()

        public_response = search_content(q="Beach", db=self.db, current_user=None)
        public_pairs = {(item.type, item.id) for item in public_response.items}
        self.assertIn(("article", public_article.aid), public_pairs)
        self.assertIn(("album", public_album.alb_id), public_pairs)
        self.assertIn(("moment", moment.mid), public_pairs)
        self.assertIn(("message", message.msg_id), public_pairs)
        self.assertNotIn(("article", encrypted_article.aid), public_pairs)

        partner_response = search_content(q="Secret", db=self.db, current_user=partner)
        partner_pairs = {(item.type, item.id) for item in partner_response.items}
        self.assertIn(("article", encrypted_article.aid), partner_pairs)

        tag_response = search_content(
            types="event",
            tags="anniversary",
            date_from=date(2026, 5, 4),
            date_to=date(2026, 5, 4),
            db=self.db,
            current_user=None,
        )
        self.assertEqual(tag_response.total, 1)
        self.assertEqual(tag_response.items[0].id, event.eid)

    def test_search_private_messages_for_owner_and_partner_only(self) -> None:
        owner = self.create_user(username="search_owner", role=UserRole.visitor, nickname="Owner")
        other = self.create_user(username="search_other", role=UserRole.visitor, nickname="Other")
        partner = self.create_user(username="search_admin", role=UserRole.partner_a, nickname="Admin")

        private_message = Message(
            author_id=owner.id,
            content="private keepsake",
            is_public=False,
            tags=["secret"],
        )
        self.db.add(private_message)
        self.db.commit()

        public_response = search_content(q="keepsake", types="message", db=self.db, current_user=None)
        self.assertEqual(public_response.total, 0)

        owner_response = search_content(q="keepsake", types="message", db=self.db, current_user=owner)
        self.assertEqual(owner_response.total, 1)
        self.assertEqual(owner_response.items[0].id, private_message.msg_id)

        other_response = search_content(q="keepsake", types="message", db=self.db, current_user=other)
        self.assertEqual(other_response.total, 0)

        partner_response = search_content(q="keepsake", types="message", db=self.db, current_user=partner)
        self.assertEqual(partner_response.total, 1)


class ContentProtectionRegressionTests(DatabaseTestCase):
    def test_article_password_protection_requires_password_and_persists_on_update(self) -> None:
        partner = self.create_user(username="article_guard", role=UserRole.partner_a, nickname="Article Guard")

        with self.assertRaises(HTTPException) as create_ctx:
            create_article(
                payload=ArticleCreateRequest(
                    title="Locked article",
                    excerpt="Hidden",
                    visibility=ContentVisibility.password_protected,
                    blocks=[],
                ),
                db=self.db,
                current_user=partner,
            )
        self.assertEqual(create_ctx.exception.status_code, 400)

        created = create_article(
            payload=ArticleCreateRequest(
                title="Public article",
                excerpt="Visible",
                visibility=ContentVisibility.public,
                blocks=[],
            ),
            db=self.db,
            current_user=partner,
        )

        with self.assertRaises(HTTPException) as patch_ctx:
            patch_article(
                aid=created.aid,
                payload=ArticlePatchRequest(visibility=ContentVisibility.password_protected),
                db=self.db,
                current_user=partner,
                response=Response(),
                if_match=None,
            )
        self.assertEqual(patch_ctx.exception.status_code, 400)

        updated = update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="Locked article",
                excerpt="Hidden",
                visibility=ContentVisibility.password_protected,
                password="vault-123",
                blocks=[],
            ),
            db=self.db,
            current_user=partner,
            response=Response(),
            if_match=None,
        )
        self.assertEqual(updated.visibility, ContentVisibility.password_protected)
        self.assertTrue(updated.requires_password)

    def test_article_update_with_blocks_preserves_and_extends_blocks(self) -> None:
        # 回归：ArticleBlockCreateRequest 一度没有 bid 字段，update_article 的
        # `item.bid` 取值直接 AttributeError —— 任何带 blocks 的 PUT 都 500。
        # 现有测试只喂过 blocks=[]，该路径从未被覆盖。
        partner = self.create_user(username="article_blocks", role=UserRole.partner_a, nickname="Blocks")
        created = create_article(
            payload=ArticleCreateRequest(
                title="Blocky article",
                blocks=[
                    ArticleBlockCreateRequest(content="第一段"),
                    ArticleBlockCreateRequest(content="第二段"),
                ],
            ),
            db=self.db,
            current_user=partner,
        )
        self.assertEqual(len(created.blocks), 2)

        updated = update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="Blocky article v2",
                # 第一个 block 回传服务端签发的 bid：作者归属重算到当前用户，
                # bid 认回原值；第二个不带 bid：按新块处理，服务端签发新标识。
                blocks=[
                    ArticleBlockCreateRequest(bid=created.blocks[0].bid, content="第一段改", sort_order=0),
                    ArticleBlockCreateRequest(content="新增段", sort_order=1),
                ],
            ),
            db=self.db,
            current_user=partner,
            response=Response(),
            if_match=str(created.version),
        )
        self.assertEqual(updated.title, "Blocky article v2")
        self.assertEqual([b.content for b in updated.blocks], ["第一段改", "新增段"])
        # 设计语义：bid 是段落的稳定标识。PUT 虽然全文重写，匹配上的段落必须保留
        # 原 bid，否则客户端每保存一次就找不到"哪一段是哪一段"（协作高亮、离线
        # 草稿对齐、评论锚点都按 bid 记账）。没匹配上的才签发新值。
        self.assertEqual(updated.blocks[0].bid, created.blocks[0].bid)
        self.assertNotEqual(updated.blocks[1].bid, created.blocks[1].bid)

    def test_article_update_without_bid_keeps_each_block_author(self) -> None:
        # Web 编辑器提交的是拍平后的 markdown，段落里没有 bid。若 PUT 一律把每个块归给
        # 当前保存者，作者一次普通保存就会抹掉伴侣那一段的署名，协作标记也跟着失真。
        # 服务端得能为"不带 bid 的现有客户端"保住作者：逐字相同的段落沿用原行。
        author = self.create_user(username="bidless_author", role=UserRole.partner_a, nickname="Author")
        partner = self.create_user(username="bidless_partner", role=UserRole.partner_b, nickname="Partner")
        created = create_article(
            payload=ArticleCreateRequest(
                title="Shared draft",
                partner_can_edit=True,
                blocks=[ArticleBlockCreateRequest(content="作者写的段落", sort_order=0)],
            ),
            db=self.db,
            current_user=author,
        )

        # 伴侣追加一段（回传时同样不带 bid）：旧段落仍是作者的，新段落归伴侣。
        partner_saved = update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="Shared draft",
                blocks=[
                    ArticleBlockCreateRequest(content="作者写的段落", sort_order=0),
                    ArticleBlockCreateRequest(content="伴侣写的段落", sort_order=1),
                ],
            ),
            db=self.db,
            current_user=partner,
            response=Response(),
            if_match=str(created.version),
        )
        self.assertEqual(
            [b.author_uid for b in partner_saved.blocks], [author.uid, partner.uid]
        )
        partner_bids = [b.bid for b in partner_saved.blocks]

        # 作者随后保存，把新段落改成自己的话：伴侣那段没动，署名必须留着，
        # bid 也必须是同一批（客户端拿它做锚点）。
        author_saved = update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="Shared draft v3",
                blocks=[
                    ArticleBlockCreateRequest(content="作者写的段落", sort_order=0),
                    ArticleBlockCreateRequest(content="伴侣写的段落", sort_order=1),
                    ArticleBlockCreateRequest(content="作者新增段", sort_order=2),
                ],
            ),
            db=self.db,
            current_user=author,
            response=Response(),
            if_match=str(partner_saved.version),
        )
        self.assertEqual(
            [b.author_uid for b in author_saved.blocks], [author.uid, partner.uid, author.uid]
        )
        self.assertEqual([b.bid for b in author_saved.blocks][:2], partner_bids)

        # 真正改写伴侣那一段时，署名要落到当前用户（不能靠"内容相似"替别人保留）。
        rewritten = update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="Shared draft v4",
                blocks=[
                    ArticleBlockCreateRequest(content="作者写的段落", sort_order=0),
                    ArticleBlockCreateRequest(content="作者替伴侣改了这一段", sort_order=1),
                    ArticleBlockCreateRequest(content="作者新增段", sort_order=2),
                ],
            ),
            db=self.db,
            current_user=author,
            response=Response(),
            if_match=str(author_saved.version),
        )
        self.assertEqual(
            [b.author_uid for b in rewritten.blocks], [author.uid, author.uid, author.uid]
        )

    def test_article_update_reuses_each_bid_at_most_once(self) -> None:
        # bid 在全表唯一。payload 里重复回传同一个 bid、或回传别篇文章的 bid 时，
        # 一律认回去会直接撞 unique 约束（500），或把别篇段落的标识搬到本篇来。
        partner = self.create_user(username="bid_reuse", role=UserRole.partner_a, nickname="Bid Reuse")
        created = create_article(
            payload=ArticleCreateRequest(
                title="Bid reuse",
                blocks=[ArticleBlockCreateRequest(content="唯一段", sort_order=0)],
            ),
            db=self.db,
            current_user=partner,
        )
        other = create_article(
            payload=ArticleCreateRequest(
                title="Other article",
                blocks=[ArticleBlockCreateRequest(content="别篇段落", sort_order=0)],
            ),
            db=self.db,
            current_user=partner,
        )
        original_bid = created.blocks[0].bid
        foreign_bid = other.blocks[0].bid

        updated = update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="Bid reuse v2",
                blocks=[
                    ArticleBlockCreateRequest(bid=original_bid, content="第一段", sort_order=0),
                    ArticleBlockCreateRequest(bid=original_bid, content="同一 bid 重复提交", sort_order=1),
                    ArticleBlockCreateRequest(bid=foreign_bid, content="别篇的标识", sort_order=2),
                ],
            ),
            db=self.db,
            current_user=partner,
            response=Response(),
            if_match=str(created.version),
        )
        self.assertEqual([b.sort_order for b in updated.blocks], [0, 1, 2])
        bids = [b.bid for b in updated.blocks]
        self.assertEqual(len(set(bids)), 3, "同一个 bid 最多复用一次")
        self.assertEqual(bids[0], original_bid)
        self.assertNotIn(foreign_bid, bids, "别篇文章的 bid 不能被本篇认走")
        # 别篇那一行原封不动：全局唯一标识不会因为一次 PUT 就搬家。
        # create_article 返回的是响应对象（只有 aid），行主键要从库里查回去比对。
        foreign_block = self.db.query(ArticleBlock).filter(ArticleBlock.bid == foreign_bid).first()
        self.assertIsNotNone(foreign_block, "别篇段落的行不能被本篇的 PUT 删掉")
        foreign_owner = self.db.query(Article).filter(Article.id == foreign_block.article_id).first()
        self.assertEqual(foreign_owner.aid, other.aid)

    def test_article_update_reserves_explicit_bid_before_content_fallback(self) -> None:
        # 同一次 PUT 里先提交一个不带 bid、内容逐字等于旧段落 X 的块，再提交一个
        # bid=X 的修改块：内容回退匹配必须把 X 留给显式回传的那一块，否则 X 的锚点
        # 被前一块抢走，客户端指向 X 的评论/高亮/离线草稿全部错位。
        author = self.create_user(username="bid_priority_author", role=UserRole.partner_a, nickname="A")
        editor = self.create_user(username="bid_priority_editor", role=UserRole.partner_b, nickname="B")
        created = create_article(
            payload=ArticleCreateRequest(
                title="Anchor priority",
                partner_can_edit=True,
                blocks=[
                    ArticleBlockCreateRequest(content="甲段", sort_order=0),
                    ArticleBlockCreateRequest(content="乙段", sort_order=1),
                ],
            ),
            db=self.db,
            current_user=author,
        )
        first_bid = created.blocks[0].bid
        second_bid = created.blocks[1].bid

        updated = update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="Anchor priority v2",
                blocks=[
                    ArticleBlockCreateRequest(content="甲段", sort_order=0),
                    ArticleBlockCreateRequest(bid=first_bid, content="甲段改", sort_order=1),
                    ArticleBlockCreateRequest(content="乙段", sort_order=2),
                ],
            ),
            db=self.db,
            current_user=editor,
            response=Response(),
            if_match=str(created.version),
        )
        clone = [b for b in updated.blocks if b.content == "甲段"]
        moved = [b for b in updated.blocks if b.content == "甲段改"]
        kept = [b for b in updated.blocks if b.content == "乙段"]
        self.assertEqual((len(clone), len(moved), len(kept)), (1, 1, 1))
        self.assertEqual(moved[0].bid, first_bid, "显式回传的 bid 必须被认回")
        self.assertNotEqual(clone[0].bid, first_bid, "逐字相同的无 bid 块不能顶掉显式锚点")
        # 无 bid 又不撞显式标识的未改动段落，仍然靠内容匹配保住原 bid 与原作者。
        self.assertEqual(kept[0].bid, second_bid)
        self.assertEqual(kept[0].author_uid, author.uid)

    def test_article_duplicate_bid_does_not_copy_the_original_author(self) -> None:
        # 同一个旧 bid 被回传两次、内容都没改：只有第一块真正继承了旧段落，第二块
        # 领的是新标识，也就不能挂着旧段落的作者署名——否则凭空多出的一段会被记成
        # 伴侣写的，collaborator_uids 与逐段署名一起被污染。
        author = self.create_user(username="dup_bid_author", role=UserRole.partner_a, nickname="A")
        editor = self.create_user(username="dup_bid_editor", role=UserRole.partner_b, nickname="B")
        created = create_article(
            payload=ArticleCreateRequest(
                title="Duplicate bid",
                partner_can_edit=True,
                blocks=[ArticleBlockCreateRequest(content="同一段", sort_order=0)],
            ),
            db=self.db,
            current_user=author,
        )
        old_bid = created.blocks[0].bid

        updated = update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="Duplicate bid v2",
                blocks=[
                    ArticleBlockCreateRequest(bid=old_bid, content="同一段", sort_order=0),
                    ArticleBlockCreateRequest(bid=old_bid, content="同一段", sort_order=1),
                ],
            ),
            db=self.db,
            current_user=editor,
            response=Response(),
            if_match=str(created.version),
        )
        blocks = sorted(updated.blocks, key=lambda b: b.sort_order)
        self.assertEqual(len({b.bid for b in blocks}), 2, "重复 bid 的第二块必须领新标识")
        self.assertEqual(blocks[0].bid, old_bid)
        self.assertEqual([b.author_uid for b in blocks], [author.uid, editor.uid])

    def test_article_rollback_demotes_a_previously_public_cover_reference(self) -> None:
        # /uploads 的"可进共享缓存"判定只看上传引用自带的 visibility，不回查文章。
        # 所以回滚这条路径也必须同步引用：从公开版本回滚到私密版本后，封面若还留着
        # public，服务端会给一张已经不再公开的图签公开缓存证明，Service Worker 就把
        # 它长期留在本机。
        author = self.create_user(username="rollback_ref_author", role=UserRole.partner_a, nickname="A")
        created = create_article(
            payload=ArticleCreateRequest(
                title="Rollback refs",
                visibility=ContentVisibility.private,
                cover_url="/uploads/rollback-cover.jpg",
                blocks=[ArticleBlockCreateRequest(content="第一段", sort_order=0)],
            ),
            db=self.db,
            current_user=author,
        )
        update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="Rollback refs",
                visibility=ContentVisibility.public,
                cover_url="/uploads/rollback-cover.jpg",
                blocks=[ArticleBlockCreateRequest(content="第一段", sort_order=0)],
            ),
            db=self.db,
            current_user=author,
            response=Response(),
            if_match=str(created.version),
        )
        self.db.expire_all()
        cover_ref = (
            self.db.query(UploadReference)
            .filter_by(file_path="/uploads/rollback-cover.jpg", content_kind="article")
            .one()
        )
        self.assertEqual(cover_ref.visibility, ContentVisibility.public.value)

        rollback_article_version(aid=created.aid, version=1, db=self.db, current_user=author)
        self.db.expire_all()
        cover_ref = (
            self.db.query(UploadReference)
            .filter_by(file_path="/uploads/rollback-cover.jpg", content_kind="article")
            .one()
        )
        self.assertEqual(
            cover_ref.visibility,
            ContentVisibility.private.value,
            "回滚到私密版本后封面引用不能再是 public，否则会被当作公开缓存",
        )

    def test_article_versions_keep_password_protection_data_but_hide_hash_in_response(self) -> None:
        partner = self.create_user(username="article_history", role=UserRole.partner_a, nickname="Article History")
        created = create_article(
            payload=ArticleCreateRequest(
                title="Versioned article",
                excerpt="Encrypted",
                visibility=ContentVisibility.password_protected,
                password="vault-456",
                blocks=[],
            ),
            db=self.db,
            current_user=partner,
        )

        article = self.db.query(Article).filter(Article.aid == created.aid).first()
        versions = list_content_versions(self.db, content_type="article", content_id=created.aid)
        self.assertTrue(versions)

        response_version = version_to_response(versions[0])
        self.assertEqual(response_version["snapshot"]["visibility"], ContentVisibility.password_protected.value)
        self.assertTrue(response_version["snapshot"]["has_password"])
        self.assertNotIn("password_hash", response_version["snapshot"])

        original_hash = article.password_hash
        article.title = "Mutated"
        article.visibility = ContentVisibility.public
        article.password_hash = None
        self.db.commit()

        apply_article_snapshot(self.db, article, versions[0].snapshot, partner)
        self.assertEqual(article.title, "Versioned article")
        self.assertEqual(article.visibility, ContentVisibility.password_protected)
        self.assertEqual(article.password_hash, original_hash)

    def test_album_password_protection_requires_password_and_persists_on_update(self) -> None:
        partner = self.create_user(username="album_guard", role=UserRole.partner_a, nickname="Album Guard")

        with self.assertRaises(HTTPException) as create_ctx:
            create_album(
                payload=AlbumCreateRequest(
                    title="Locked album",
                    visibility=ContentVisibility.password_protected,
                    media_items=[],
                ),
                db=self.db,
                current_user=partner,
            )
        self.assertEqual(create_ctx.exception.status_code, 400)

        created = create_album(
            payload=AlbumCreateRequest(
                title="Public album",
                visibility=ContentVisibility.public,
                media_items=[],
            ),
            db=self.db,
            current_user=partner,
        )

        with self.assertRaises(HTTPException) as patch_ctx:
            patch_album(
                alb_id=created.alb_id,
                payload=AlbumPatchRequest(visibility=ContentVisibility.password_protected),
                db=self.db,
                current_user=partner,
            )
        self.assertEqual(patch_ctx.exception.status_code, 400)

        updated = update_album(
            alb_id=created.alb_id,
            payload=AlbumCreateRequest(
                title="Locked album",
                visibility=ContentVisibility.password_protected,
                password="vault-789",
                media_items=[],
            ),
            db=self.db,
            current_user=partner,
        )
        self.assertEqual(updated.visibility, ContentVisibility.password_protected)
        self.assertTrue(updated.requires_password)


class VisibilityPolicyRegressionTests(DatabaseTestCase):
    def test_content_visibility_enum_is_shared_by_articles_and_albums(self) -> None:
        from app.models.album import ContentVisibility as AlbumVisibility
        from app.models.article import ContentVisibility as ArticleVisibility
        from app.models.content_visibility import ContentVisibility

        self.assertIs(ArticleVisibility, ContentVisibility)
        self.assertIs(AlbumVisibility, ContentVisibility)

    def test_visibility_levels_are_centralized(self) -> None:
        owner = self.create_user(username="policy_owner", role=UserRole.visitor, nickname="Owner")
        other = self.create_user(username="policy_other", role=UserRole.visitor, nickname="Other")
        partner = self.create_user(username="policy_partner", role=UserRole.partner_a, nickname="Partner")

        self.assertEqual(VisibilityPolicy.normalize("public"), VisibilityLevel.public)
        self.assertEqual(VisibilityPolicy.normalize("partners_only"), VisibilityLevel.partners_only)
        self.assertTrue(VisibilityPolicy.can_view_level(VisibilityLevel.public, None))
        self.assertFalse(VisibilityPolicy.can_view_level(VisibilityLevel.partners_only, other))
        self.assertTrue(VisibilityPolicy.can_view_level(VisibilityLevel.partners_only, partner))
        self.assertFalse(VisibilityPolicy.can_view_level(VisibilityLevel.encrypted, None))
        self.assertTrue(VisibilityPolicy.can_view_level(VisibilityLevel.encrypted, partner))
        self.assertTrue(VisibilityPolicy.can_view_level(VisibilityLevel.private, owner, owner_id=owner.id))
        self.assertFalse(VisibilityPolicy.can_view_level(VisibilityLevel.private, other, owner_id=owner.id))
        self.assertFalse(VisibilityPolicy.can_view_level(VisibilityLevel.private, partner, owner_id=owner.id))
        self.assertTrue(
            VisibilityPolicy.can_view_level(
                VisibilityLevel.private,
                partner,
                owner_id=owner.id,
                partners_can_view_private=True,
            )
        )

    def test_article_drafts_respect_owner_and_co_edit_rules(self) -> None:
        author = self.create_user(username="draft_author", role=UserRole.partner_a, nickname="Author")
        partner = self.create_user(username="draft_partner", role=UserRole.partner_b, nickname="Partner")

        article = Article(
            author_id=author.id,
            title="private draft",
            status=ArticleStatus.draft,
            partner_can_edit=False,
        )
        self.db.add(article)
        self.db.commit()
        self.db.refresh(article)

        self.assertTrue(VisibilityPolicy.can_view_article(article, author))
        self.assertFalse(VisibilityPolicy.can_view_article(article, partner))

        article.partner_can_edit = True
        self.assertTrue(VisibilityPolicy.can_view_article(article, partner))

    def test_article_draft_query_filter_requires_owner_or_co_edit(self) -> None:
        author = self.create_user(username="draft_query_author", role=UserRole.partner_a, nickname="Author")
        partner = self.create_user(username="draft_query_partner", role=UserRole.partner_b, nickname="Partner")
        visitor = self.create_user(username="draft_query_visitor", role=UserRole.visitor, nickname="Visitor")

        private_draft = Article(
            author_id=author.id,
            title="query private draft",
            status=ArticleStatus.draft,
            partner_can_edit=False,
        )
        shared_draft = Article(
            author_id=author.id,
            title="query shared draft",
            status=ArticleStatus.draft,
            partner_can_edit=True,
        )
        self.db.add_all([private_draft, shared_draft])
        self.db.commit()

        partner_titles = {
            item.title
            for item in self.db.query(Article)
            .filter(VisibilityPolicy.article_query_filter(partner))
            .all()
        }
        self.assertNotIn("query private draft", partner_titles)
        self.assertIn("query shared draft", partner_titles)

        author_titles = {
            item.title
            for item in self.db.query(Article)
            .filter(VisibilityPolicy.article_query_filter(author))
            .all()
        }
        self.assertEqual(author_titles, {"query private draft", "query shared draft"})

        visitor_titles = {
            item.title
            for item in self.db.query(Article)
            .filter(VisibilityPolicy.article_query_filter(visitor))
            .all()
        }
        self.assertEqual(visitor_titles, set())

    def test_private_messages_are_listed_only_for_owner_or_partner(self) -> None:
        owner = self.create_user(username="message_owner", role=UserRole.visitor, nickname="Owner")
        other = self.create_user(username="message_other", role=UserRole.visitor, nickname="Other")
        partner = self.create_user(username="message_partner", role=UserRole.partner_a, nickname="Partner")

        public_message = Message(author_id=owner.id, content="public", is_public=True)
        owner_private = Message(author_id=owner.id, content="owner private", is_public=False)
        other_private = Message(author_id=other.id, content="other private", is_public=False)
        self.db.add_all([public_message, owner_private, other_private])
        self.db.commit()

        owner_response = list_messages(include_private=True, db=self.db, current_user=owner)
        self.assertEqual({item.content for item in owner_response.items}, {"public", "owner private"})

        partner_response = list_messages(include_private=True, db=self.db, current_user=partner)
        self.assertEqual({item.content for item in partner_response.items}, {"public", "owner private", "other private"})

        with self.assertRaises(HTTPException) as ctx:
            delete_message(msg_id=public_message.msg_id, db=self.db, current_user=other)
        self.assertEqual(ctx.exception.status_code, 403)


class StorageAndRecycleRegressionTests(DatabaseTestCase):
    def test_upload_reference_collector_includes_site_setting_partner_avatars(self) -> None:
        setting = SiteSetting(
            id=1,
            partner_a_avatar="http://localhost/uploads/avatars/partner-a.png",
            partner_b_avatar="/uploads/avatars/partner-b.png",
        )
        self.db.merge(setting)
        self.db.commit()

        refs = _collect_referenced_upload_paths(self.db)
        ref_paths = {path.as_posix() for path in refs}
        self.assertTrue(any(path.endswith("/uploads/avatars/partner-a.png") for path in ref_paths))
        self.assertTrue(any(path.endswith("/uploads/avatars/partner-b.png") for path in ref_paths))

    def test_couple_avatars_are_servable_to_anonymous_and_visitor_viewers(self) -> None:
        """Couple avatars live on the public homepage hero, so the media-serving
        gate must let anonymous visitors (and logged-in non-partners) load them.

        Regression: ``can_access_upload_reference`` previously required
        ``is_partner`` for ``site_setting`` refs, which made the homepage avatar
        return 401/403 for everyone who was not a partner.
        """
        setting = SiteSetting(
            id=1,
            partner_a_avatar="/uploads/avatars/partner-a.png",
            partner_b_avatar="/uploads/avatars/partner-b.png",
        )
        self.db.merge(setting)
        self.db.commit()
        stored_setting = self.db.query(SiteSetting).filter(SiteSetting.id == 1).first()
        sync_site_setting_upload_references(self.db, stored_setting)
        self.db.commit()

        avatar_refs = (
            self.db.query(UploadReference)
            .filter(UploadReference.content_kind == "site_setting")
            .all()
        )
        self.assertTrue(avatar_refs, "expected site_setting upload references to exist")

        visitor = self.create_user(username="avatar_visitor", role=UserRole.visitor, nickname="Visitor")
        partner = self.create_user(username="avatar_partner", role=UserRole.partner_a, nickname="Partner")

        for ref in avatar_refs:
            self.assertTrue(can_access_upload_reference(ref, None))
            self.assertTrue(can_access_upload_reference(ref, visitor))
            self.assertTrue(can_access_upload_reference(ref, partner))

    def test_recycle_bin_hard_delete_cascades_article_dependencies(self) -> None:
        partner = self.create_user(username="recycle_admin", role=UserRole.partner_a, nickname="Recycle Admin")
        article = Article(
            author_id=partner.id,
            title="Deleted article",
            status=ArticleStatus.published,
            deleted_at=datetime.now(timezone.utc),
        )
        self.db.add(article)
        self.db.flush()

        self.db.add(
            Comment(
                target_type=CommentTargetType.article,
                target_id=article.aid,
                author_id=partner.id,
                content="comment",
            )
        )
        self.db.add(
            ContentVersion(
                content_type="article",
                content_id=article.aid,
                version=1,
                title=article.title,
                snapshot={"title": article.title},
                actor_id=partner.id,
            )
        )
        self.db.add(
            UploadReference(
                file_path="uploads/articles/deleted.png",
                content_kind="article",
                content_id=article.id,
                slot="cover",
            )
        )
        self.db.commit()

        permanently_delete_item(type="article", id=article.aid, db=self.db, current_user=partner)

        self.assertIsNone(self.db.query(Article).filter(Article.aid == article.aid).first())
        self.assertEqual(
            self.db.query(Comment)
            .filter(Comment.target_type == CommentTargetType.article, Comment.target_id == article.aid)
            .count(),
            0,
        )
        self.assertEqual(
            self.db.query(ContentVersion)
            .filter(ContentVersion.content_type == "article", ContentVersion.content_id == article.aid)
            .count(),
            0,
        )
        self.assertEqual(
            self.db.query(UploadReference)
            .filter(UploadReference.content_kind == "article", UploadReference.content_id == article.id)
            .count(),
            0,
        )


class TimelineRegressionTests(DatabaseTestCase):
    def test_create_comment_enforces_moment_visibility(self) -> None:
        author = self.create_user(username="timeline_owner", role=UserRole.partner_a, nickname="Timeline Owner")
        visitor = self.create_user(username="timeline_guest", role=UserRole.visitor, nickname="Timeline Guest")

        moment = Moment(
            author_id=author.id,
            content="private moment",
            media_urls=[],
            visibility=MomentVisibility.partners_only,
        )
        self.db.add(moment)
        self.db.commit()
        self.db.refresh(moment)

        with self.assertRaises(HTTPException) as ctx:
            create_comment(
                mid=moment.mid,
                payload=CommentCreateRequest(content="hello"),
                db=self.db,
                current_user=visitor,
            )
        self.assertEqual(ctx.exception.status_code, 403)

    def test_create_comment_sets_generic_target_fields(self) -> None:
        author = self.create_user(username="timeline_target", role=UserRole.partner_a, nickname="Timeline Target")
        moment = Moment(
            author_id=author.id,
            content="public moment",
            media_urls=[],
            visibility=MomentVisibility.public,
        )
        self.db.add(moment)
        self.db.commit()
        self.db.refresh(moment)

        create_comment(
            mid=moment.mid,
            payload=CommentCreateRequest(content="hello there"),
            db=self.db,
            current_user=author,
        )

        comment = self.db.query(Comment).order_by(Comment.id.desc()).first()
        self.assertEqual(comment.target_type, CommentTargetType.moment)
        self.assertEqual(comment.target_id, moment.mid)

    def test_single_moment_get_returns_comment_tree_and_enforces_visibility(self) -> None:
        # 离线写队列在幂等冲突后要复查"赢家那条评论到底在不在"，走的是
        # GET /v1/timeline/<mid>（见 web/src/lib/offline/outbox.js 的
        # completeResolvedComment）。这条路由必须真的存在、必须带评论树，而且可见性
        # 要与时间轴列表同源——不能为了"复查一下"开出一个能越权读评论的口子。
        author = self.create_user(username="moment_get_author", role=UserRole.partner_a, nickname="Get Author")
        visitor = self.create_user(username="moment_get_visitor", role=UserRole.visitor, nickname="Get Visitor")
        moment = Moment(
            author_id=author.id,
            content="partners only moment",
            media_urls=[],
            visibility=MomentVisibility.partners_only,
        )
        self.db.add(moment)
        self.db.commit()
        self.db.refresh(moment)
        create_comment(
            mid=moment.mid,
            payload=CommentCreateRequest(content="评论正文"),
            db=self.db,
            current_user=author,
        )

        seen = get_moment(mid=moment.mid, db=self.db, current_user=author)
        self.assertEqual(seen.mid, moment.mid)
        self.assertEqual([c.content for c in seen.comments], ["评论正文"])

        # 读不到就是 404，不是"200 但评论为空"：后者会把"这条动态存在"泄露出去。
        with self.assertRaises(HTTPException) as ctx:
            get_moment(mid=moment.mid, db=self.db, current_user=visitor)
        self.assertEqual(ctx.exception.status_code, 404)

        # 路径参数路由不能把 /memories 吞成一条 mid（声明顺序回归）。
        self.assertIsInstance(list_memories(db=self.db, current_user=author), list)

    def test_list_moments_pushes_visibility_and_pagination_to_sql(self) -> None:
        author = self.create_user(username="timeline_admin", role=UserRole.partner_a, nickname="Timeline Admin")

        for index in range(6):
            self.db.add(
                Moment(
                    author_id=author.id,
                    content=f"private-{index}",
                    media_urls=[],
                    visibility=MomentVisibility.partners_only,
                    timestamp=datetime(2026, 1, index + 1, tzinfo=timezone.utc),
                )
            )
        self.db.add(
            Moment(
                author_id=author.id,
                content="public-item",
                media_urls=[],
                visibility=MomentVisibility.public,
                timestamp=datetime(2025, 1, 1, tzinfo=timezone.utc),
            )
        )
        self.db.commit()

        statements: list[str] = []

        def _capture_sql(_, __, statement: str, ___, ____, _____) -> None:
            statements.append(statement)

        sqlalchemy_event.listen(self.engine, "before_cursor_execute", _capture_sql)
        try:
            response = list_moments(
                page=1,
                page_size=5,
                sort="desc",
                db=self.db,
                current_user=None,
            )
        finally:
            sqlalchemy_event.remove(self.engine, "before_cursor_execute", _capture_sql)

        self.assertEqual(response.total, 1)
        self.assertEqual(len(response.items), 1)
        self.assertEqual(response.items[0].content, "public-item")

        lower_statements = [stmt.lower() for stmt in statements]
        moment_page_queries = [stmt for stmt in lower_statements if "from moments" in stmt and "order by" in stmt]
        self.assertTrue(moment_page_queries)
        self.assertTrue(any("moments.visibility" in stmt and "limit" in stmt for stmt in moment_page_queries))

        count_queries = [stmt for stmt in lower_statements if "from moments" in stmt and "count(" in stmt]
        self.assertTrue(count_queries)
        self.assertTrue(any("moments.visibility" in stmt for stmt in count_queries))


class CottageQuestionRegressionTests(DatabaseTestCase):
    def test_daily_question_stays_blind_until_both_partners_answer(self) -> None:
        partner_a = self.create_user(username="question_a", role=UserRole.partner_a, nickname="Question A")
        partner_b = self.create_user(username="question_b", role=UserRole.partner_b, nickname="Question B")

        created = create_question(
            payload=DailyQuestionCreateRequest(
                question_date=date(2026, 6, 19),
                prompt="What should we remember about today?",
            ),
            db=self.db,
            current_user=partner_a,
        )
        self.assertFalse(created.revealed)
        self.assertEqual(created.answered_count, 0)

        with self.assertRaises(HTTPException) as duplicate_ctx:
            create_question(
                payload=DailyQuestionCreateRequest(
                    question_date=date(2026, 6, 19),
                    prompt="Duplicate question",
                ),
                db=self.db,
                current_user=partner_b,
            )
        self.assertEqual(duplicate_ctx.exception.status_code, 409)

        after_a = answer_question(
            qid=created.qid,
            payload=DailyQuestionAnswerRequest(content="I loved the quiet breakfast."),
            db=self.db,
            current_user=partner_a,
        )
        self.assertFalse(after_a.revealed)
        self.assertEqual(after_a.answered_count, 1)
        mine = next(item for item in after_a.answers if item.is_self)
        other = next(item for item in after_a.answers if not item.is_self)
        self.assertTrue(mine.content_visible)
        self.assertEqual(mine.content, "I loved the quiet breakfast.")
        self.assertFalse(other.content_visible)
        self.assertIsNone(other.content)

        seen_by_b = get_today_question(
            on=date(2026, 6, 19),
            db=self.db,
            current_user=partner_b,
        ).item
        self.assertIsNotNone(seen_by_b)
        partner_a_answer = next(item for item in seen_by_b.answers if item.author_uid == partner_a.uid)
        self.assertTrue(partner_a_answer.answered)
        self.assertFalse(partner_a_answer.content_visible)
        self.assertIsNone(partner_a_answer.content)

        after_b = answer_question(
            qid=created.qid,
            payload=DailyQuestionAnswerRequest(content="Your laugh when the coffee spilled."),
            db=self.db,
            current_user=partner_b,
        )
        self.assertTrue(after_b.revealed)
        self.assertEqual(after_b.answered_count, 2)
        self.assertEqual(
            {item.content for item in after_b.answers},
            {"I loved the quiet breakfast.", "Your laugh when the coffee spilled."},
        )

    def test_daily_question_models_are_imported_for_create_all(self) -> None:
        self.assertIn(DailyQuestion.__tablename__, Base.metadata.tables)
        self.assertIn(DailyQuestionAnswer.__tablename__, Base.metadata.tables)


class CottageNewModulesRegressionTests(DatabaseTestCase):
    def test_cottage_plans_can_be_completed_and_counted(self) -> None:
        partner_a = self.create_user(username="plan_a", role=UserRole.partner_a, nickname="Plan A")
        self.create_user(username="plan_b", role=UserRole.partner_b, nickname="Plan B")

        created = create_plan(
            payload=CottagePlanCreateRequest(
                title="Weekend picnic",
                description="Bring fruit and a blanket.",
                plan_date=date(2026, 6, 20),
                checklist=[
                    PlanChecklistItem(text="Buy strawberries"),
                    PlanChecklistItem(text="Charge camera", done=True),
                ],
            ),
            db=self.db,
            current_user=partner_a,
        )
        self.assertEqual(created.status, "planned")
        self.assertEqual(len(created.checklist), 2)

        completed = complete_plan(pid=created.pid, db=self.db, current_user=partner_a)
        self.assertEqual(completed.status, "done")
        self.assertIsNotNone(completed.completed_at)

        response = list_plans(status_filter=None, db=self.db, current_user=partner_a)
        self.assertEqual(response.total, 1)
        self.assertEqual(response.completed, 1)
        self.assertEqual(response.active, 0)

    def test_due_cottage_reminder_creates_deduped_notification(self) -> None:
        partner_a = self.create_user(username="reminder_a", role=UserRole.partner_a, nickname="Reminder A")
        partner_b = self.create_user(username="reminder_b", role=UserRole.partner_b, nickname="Reminder B")

        created = create_reminder(
            payload=CottageReminderCreateRequest(
                title="Drink water",
                note="Tiny care reminder.",
                remind_at=datetime.now(timezone.utc) - timedelta(minutes=5),
                audience="both",
            ),
            db=self.db,
            current_user=partner_a,
        )
        self.assertTrue(created.is_due)

        create_due_cottage_reminders(self.db, partner_b)
        create_due_cottage_reminders(self.db, partner_b)
        self.db.commit()

        notifications = (
            self.db.query(Notification)
            .filter(
                Notification.recipient_id == partner_b.id,
                Notification.type == "cottage_reminder.due",
                Notification.source_id == created.rid,
            )
            .all()
        )
        self.assertEqual(len(notifications), 1)

        done = mark_reminder_done(rid=created.rid, db=self.db, current_user=partner_b)
        self.assertTrue(done.is_done)
        listing = list_reminders(include_done=True, db=self.db, current_user=partner_b)
        self.assertEqual(listing.done, 1)

    def test_monthly_report_includes_new_cottage_activity(self) -> None:
        now = datetime.now(timezone.utc)
        partner_a = self.create_user(username="report_a", role=UserRole.partner_a, nickname="Report A")
        self.create_user(username="report_b", role=UserRole.partner_b, nickname="Report B")

        plan = create_plan(
            payload=CottagePlanCreateRequest(title="Finish report plan"),
            db=self.db,
            current_user=partner_a,
        )
        complete_plan(pid=plan.pid, db=self.db, current_user=partner_a)
        create_reminder(
            payload=CottageReminderCreateRequest(
                title="Report reminder",
                remind_at=now + timedelta(hours=1),
                audience="both",
            ),
            db=self.db,
            current_user=partner_a,
        )

        report = monthly_report(year=now.year, month=now.month, db=self.db, current_user=partner_a)
        self.assertGreaterEqual(report.stats["plans_created"], 1)
        self.assertGreaterEqual(report.stats["plans_completed"], 1)
        self.assertGreaterEqual(report.stats["reminders_created"], 1)
        self.assertTrue(any(item.kind == "plan" for item in report.highlights))

    def test_new_cottage_models_are_imported_for_create_all(self) -> None:
        self.assertIn(CottagePlan.__tablename__, Base.metadata.tables)
        self.assertIn(CottageReminder.__tablename__, Base.metadata.tables)


class FrontendRegressionTests(unittest.TestCase):
    PROJECT_ROOT = Path(__file__).resolve().parents[2]

    def test_auth_store_bootstraps_cookie_session_state(self) -> None:
        auth_store = (self.PROJECT_ROOT / "web" / "src" / "stores" / "auth.js").read_text(encoding="utf-8")
        self.assertIn("fetchMe()", auth_store)
        self.assertIn('setAuthToken("legacy", user.role)', auth_store)
        self.assertIn('token: computed(() => isAuth.value ? "legacy" : "")', auth_store)

    def test_auth_is_initialized_before_router_mount(self) -> None:
        main_js = (self.PROJECT_ROOT / "web" / "src" / "main.js").read_text(encoding="utf-8")
        self.assertIn("initAuth()", main_js)
        self.assertIn("createApp(App)", main_js)
        self.assertLess(main_js.index("initAuth()"), main_js.index("createApp(App)"))

    def test_router_guard_checks_bootstrap_and_initializes_auth_for_protected_routes(self) -> None:
        router_js = (self.PROJECT_ROOT / "web" / "src" / "router" / "index.js").read_text(encoding="utf-8")
        self.assertIn("fetchBootstrapStatus", router_js)
        self.assertIn('next({ name: "setup" })', router_js)
        self.assertIn("const { canManageContent, token, initAuth } = useAuth();", router_js)
        self.assertIn("if (to.meta.requiresAuth || to.meta.requiresPartner)", router_js)
        self.assertIn("await initAuth();", router_js)

    def test_auth_store_clears_state_on_logout_and_unauthorized(self) -> None:
        auth_store = (self.PROJECT_ROOT / "web" / "src" / "stores" / "auth.js").read_text(encoding="utf-8")
        self.assertIn(
            "setUnauthorizedHandler(() => clearAuthState({ wipeOffline: false }))",
            auth_store,
        )
        # 全局 401 属于被动过期：直接传 clearAuthState 会按默认参数把离线写队列和
        # 草稿一起清掉，而这些正是用户重新登录后最想保住的内容。默认参数本身也要
        # 站在保数据这一侧——漏传 wipeOffline 的调用方等同于被动清场，不该删库。
        self.assertNotIn("setUnauthorizedHandler(clearAuthState)", auth_store)
        self.assertIn("wipeOffline = false } = {}", auth_store)
        self.assertIn("if (wipeOffline) {", auth_store)
        # 下面比的是完整调用文本而不是 `disposeResources` 那一小截：显式登出那次
        # 必须带上 `wipeOffline: true`，自 a118f6a 起源码里已没有只带 disposeResources
        # 的写法。
        self.assertIn("clearAuthState({ disposeResources: true, wipeOffline: true })", auth_store)
        self.assertIn('localStorage.setItem(LOGOUT_PENDING_KEY, "true")', auth_store)
        self.assertIn("pendingLogoutPromise = logoutApi()", auth_store)
        self.assertLess(
            auth_store.index(
                "clearAuthState({ disposeResources: true, wipeOffline: true })",
                auth_store.index("async function logout()"),
            ),
            auth_store.index("return retryPendingLogout()", auth_store.index("async function logout()")),
        )
        self.assertIn("return true", auth_store)
        self.assertIn("return false", auth_store)
        self.assertIn('localStorage.removeItem("love_is_auth")', auth_store)

    def test_api_normalizes_relative_and_absolute_base_urls(self) -> None:
        api_js = (self.PROJECT_ROOT / "web" / "src" / "lib" / "api.js").read_text(encoding="utf-8")
        self.assertIn("function normalizeApiBaseUrl(value)", api_js)
        self.assertIn('return "/api";', api_js)
        self.assertIn("new URL(suffix, assetBaseOrigin).toString()", api_js)

    def test_parse_error_maps_invalid_credentials_detail(self) -> None:
        helpers_js = (self.PROJECT_ROOT / "web" / "src" / "utils" / "helpers.js").read_text(encoding="utf-8")
        locale_json = (self.PROJECT_ROOT / "web" / "src" / "locales" / "zh-CN.json").read_text(
            encoding="utf-8"
        )
        self.assertIn('detail === "Could not validate credentials"', helpers_js)
        self.assertIn('return t("errors.loginWrongCredentials");', helpers_js)
        self.assertIn('"loginWrongCredentials": "账号或密码不对，请再试一次"', locale_json)


    def test_cottage_daily_questions_are_registered_in_web_app(self) -> None:
        api_js = (self.PROJECT_ROOT / "web" / "src" / "lib" / "api.js").read_text(encoding="utf-8")
        router_js = (self.PROJECT_ROOT / "web" / "src" / "router" / "index.js").read_text(encoding="utf-8")
        modules_js = (self.PROJECT_ROOT / "web" / "src" / "views" / "cottage" / "modules.js").read_text(
            encoding="utf-8"
        )
        view_path = (
            self.PROJECT_ROOT
            / "web"
            / "src"
            / "views"
            / "cottage"
            / "questions"
            / "CottageQuestionsView.vue"
        )

        self.assertIn("/v1/cottage/questions/today", api_js)
        self.assertIn("answerDailyQuestion", api_js)
        self.assertIn('path: "questions"', router_js)
        self.assertIn("CottageQuestionsView.vue", router_js)
        self.assertIn('to: "/cottage/questions"', modules_js)
        self.assertTrue(view_path.exists())

    def test_new_cottage_modules_are_registered_in_web_app(self) -> None:
        api_js = (self.PROJECT_ROOT / "web" / "src" / "lib" / "api.js").read_text(encoding="utf-8")
        router_js = (self.PROJECT_ROOT / "web" / "src" / "router" / "index.js").read_text(encoding="utf-8")
        modules_js = (self.PROJECT_ROOT / "web" / "src" / "views" / "cottage" / "modules.js").read_text(
            encoding="utf-8"
        )
        layout_vue = (self.PROJECT_ROOT / "web" / "src" / "layouts" / "MainLayout.vue").read_text(encoding="utf-8")

        for path, component, helper in (
            ("/cottage/plans", "CottagePlansView.vue", "fetchCottagePlans"),
            ("/cottage/reminders", "CottageRemindersView.vue", "fetchCottageReminders"),
            ("/cottage/reports", "CottageReportsView.vue", "fetchCottageMonthlyReport"),
        ):
            self.assertIn(path, modules_js)
            self.assertIn(component, router_js)
            self.assertIn(helper, api_js)
            self.assertTrue((self.PROJECT_ROOT / "web" / "src" / "views" / "cottage" / path.split("/")[-1] / component).exists())

        self.assertIn('"cottage-plans"', layout_vue)
        self.assertIn('"cottage-reminders"', layout_vue)
        self.assertIn('"cottage-reports"', layout_vue)


class DeploymentRegressionTests(unittest.TestCase):
    PROJECT_ROOT = Path(__file__).resolve().parents[2]

    def test_production_compose_passes_bootstrap_token_and_frontend_api_base(self) -> None:
        compose = (self.PROJECT_ROOT / "docker-compose.prod.yml").read_text(encoding="utf-8")
        self.assertIn("BOOTSTRAP_SETUP_TOKEN", compose)
        self.assertIn("VITE_API_BASE_URL", compose)
        self.assertIn("args:", compose)

    def test_frontend_production_dockerfile_accepts_runtime_api_base_arg(self) -> None:
        dockerfile = (self.PROJECT_ROOT / "web" / "Dockerfile.prod").read_text(encoding="utf-8")
        self.assertIn("ARG VITE_API_BASE_URL=/api", dockerfile)
        self.assertIn("ENV VITE_API_BASE_URL=$VITE_API_BASE_URL", dockerfile)
        self.assertIn("RUN npm ci", dockerfile)

    def test_nginx_uses_prefix_match_for_uploads(self) -> None:
        nginx_conf = (self.PROJECT_ROOT / "nginx" / "conf.d" / "love-journal.conf").read_text(encoding="utf-8")
        self.assertIn("location ^~ /uploads/", nginx_conf)

    def test_production_compose_passes_web_push_settings_to_backend(self) -> None:
        compose = (self.PROJECT_ROOT / "docker-compose.prod.yml").read_text(encoding="utf-8")
        self.assertIn("WEB_PUSH_ENABLED", compose)
        self.assertIn("WEB_PUSH_VAPID_PUBLIC_KEY", compose)
        self.assertIn("WEB_PUSH_VAPID_PRIVATE_KEY", compose)
        self.assertIn("WEB_PUSH_SUBJECT", compose)

    def test_nginx_does_not_immutably_cache_pwa_entrypoints(self) -> None:
        edge_nginx = (self.PROJECT_ROOT / "nginx" / "conf.d" / "love-journal.conf").read_text(encoding="utf-8")
        web_nginx = (self.PROJECT_ROOT / "web" / "nginx.conf").read_text(encoding="utf-8")

        for config_text in (edge_nginx, web_nginx):
            self.assertIn("location = /sw.js", config_text)
            self.assertIn("location = /manifest.webmanifest", config_text)
            self.assertIn("no-cache", config_text)

    def test_production_examples_and_guides_reference_bootstrap_setup(self) -> None:
        env_example = (self.PROJECT_ROOT / ".env.production.example").read_text(encoding="utf-8")
        guide = (self.PROJECT_ROOT / "DEPLOYMENT_GUIDE.md").read_text(encoding="utf-8")
        checklist = (self.PROJECT_ROOT / "DEPLOYMENT_CHECKLIST.md").read_text(encoding="utf-8")

        self.assertIn("BOOTSTRAP_SETUP_TOKEN", env_example)
        self.assertIn("VITE_API_BASE_URL=/api", env_example)
        self.assertIn("BOOTSTRAP_SETUP_TOKEN", guide)
        self.assertIn("X-Bootstrap-Token", guide)
        self.assertIn("BOOTSTRAP_SETUP_TOKEN", checklist)


class BackupRestoreRegressionTests(unittest.TestCase):
    """Guards the backup/restore schema-version contract.

    Regression: ``BACKUP_SCHEMA_VERSION`` was bumped to ``v4`` (E2EE vault) while
    ``SUPPORTED_VERSIONS`` still only listed v1–v3, so ``/export/restore`` (and
    its preflight) rejected every backup the server itself produced with
    "不支持的备份版本 'v4'". The export format must always be restorable.
    """

    def test_current_export_version_is_restorable(self) -> None:
        from app.api.v1.export import BACKUP_SCHEMA_VERSION, SUPPORTED_VERSIONS

        self.assertIn(BACKUP_SCHEMA_VERSION, SUPPORTED_VERSIONS)

    def test_preflight_accepts_backup_written_with_current_version(self) -> None:
        import tempfile
        import zipfile

        from app.api.v1.export import BACKUP_SCHEMA_VERSION, _preflight_check_zip

        with tempfile.TemporaryDirectory() as tmp:
            zip_path = Path(tmp) / "backup.zip"
            data_payload = {
                "meta": {
                    "schema_version": BACKUP_SCHEMA_VERSION,
                    "backup_id": "regression",
                    "counts": {},
                }
            }
            manifest_payload = {
                "schema_version": BACKUP_SCHEMA_VERSION,
                "backup_id": "regression",
            }
            with zipfile.ZipFile(zip_path, "w") as zf:
                zf.writestr("data.json", json.dumps(data_payload))
                zf.writestr("manifest.json", json.dumps(manifest_payload))
                zf.writestr("uploads/.keep", "")

            report = _preflight_check_zip(zip_path)

        self.assertTrue(report["ok"], report["errors"])
        self.assertEqual(report["errors"], [])
