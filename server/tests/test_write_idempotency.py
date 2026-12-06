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

"""Idempotency-Key replay behaviour for the offline write queue endpoints.

Covers the generic registry introduced for the web outbox (articles and
comments). Moment/CheckIn/Chat have their own column-based replay paths and
are covered by their respective suites.
"""

from __future__ import annotations

import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.api.deps import get_current_user, get_optional_user, get_token, get_token_optional
from app.core.config import settings
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models.site_setting import SiteSetting
from app.models.user import User, UserRole


class WriteIdempotencyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        Base.metadata.create_all(bind=cls.engine)
        cls.SessionLocal = sessionmaker(
            bind=cls.engine,
            autoflush=False,
            autocommit=False,
            class_=Session,
        )

        db = cls.SessionLocal()
        try:
            user = User(
                username="idem_user",
                nickname="Idem User",
                role=UserRole.partner_a,
                password_hash="x",
            )
            db.add(user)
            db.add(SiteSetting(id=1, site_name="Test Site"))
            db.commit()
            db.refresh(user)
            cls.user_id = int(user.id)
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
                user = db.query(User).filter(User.id == cls.user_id).first()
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
        cls.client = TestClient(app)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.client.close()
        app.dependency_overrides.clear()
        cls.engine.dispose()

    def setUp(self) -> None:
        db = self.SessionLocal()
        try:
            db.execute(text("DELETE FROM idempotency_records"))
            db.execute(text("DELETE FROM comments"))
            db.execute(text("DELETE FROM article_blocks"))
            db.execute(text("DELETE FROM articles"))
            db.execute(text("DELETE FROM moments"))
            db.commit()
        finally:
            db.close()

    def _article_payload(self, title: str = "Offline draft") -> dict:
        return {
            "title": title,
            "status": "Draft",
            "visibility": "public",
            "blocks": [{"block_type": "Paragraph", "content": "hello", "sort_order": 0}],
        }

    def test_article_responses_expose_cover_url(self) -> None:
        """`cover_url` 是编辑态字段，响应必须回传。

        不回传时前端加载后拿不到封面，原样 PUT 就会把它抹成 null（改一次正文丢一次
        封面）；离线写队列的 409 消歧按 payload 逐字段比对（设计文档 §6.3），也比不了。
        """
        payload = self._article_payload(title="Cover roundtrip")
        payload["cover_url"] = "/uploads/articles/cover.png"
        created = self.client.post("/v1/articles", json=payload)
        self.assertEqual(created.status_code, 201)
        self.assertEqual(created.json()["cover_url"], "/uploads/articles/cover.png")

        aid = created.json()["aid"]
        detail = self.client.get(f"/v1/articles/{aid}")
        self.assertEqual(detail.status_code, 200)
        self.assertEqual(detail.json()["cover_url"], "/uploads/articles/cover.png")

        cleared = dict(payload)
        cleared["cover_url"] = None
        patched = self.client.put(f"/v1/articles/{aid}", json=cleared)
        self.assertEqual(patched.status_code, 200)
        self.assertIsNone(patched.json()["cover_url"])

    def test_article_create_replays_same_key_to_original_resource(self) -> None:
        headers = {"Idempotency-Key": "key-article-1"}

        first = self.client.post("/v1/articles", json=self._article_payload(), headers=headers)
        self.assertEqual(first.status_code, 201, msg=first.text)
        aid = first.json()["aid"]

        replay = self.client.post(
            "/v1/articles", json=self._article_payload("Rewritten title"), headers=headers
        )
        self.assertEqual(replay.status_code, 201, msg=replay.text)
        self.assertEqual(replay.json()["aid"], aid)

        # 列表接口默认可能只返回已发布文章，直接按 DB 计数断言无重复。
        db = self.SessionLocal()
        try:
            count = db.execute(text("SELECT COUNT(*) FROM articles")).scalar_one()
            title = db.execute(text("SELECT title FROM articles")).scalar_one()
        finally:
            db.close()
        self.assertEqual(count, 1)
        self.assertEqual(title, "Offline draft")

    def test_article_create_different_keys_create_distinct_articles(self) -> None:
        first = self.client.post(
            "/v1/articles", json=self._article_payload(), headers={"Idempotency-Key": "key-a"}
        )
        second = self.client.post(
            "/v1/articles", json=self._article_payload(), headers={"Idempotency-Key": "key-b"}
        )
        self.assertEqual(first.status_code, 201, msg=first.text)
        self.assertEqual(second.status_code, 201, msg=second.text)
        self.assertNotEqual(first.json()["aid"], second.json()["aid"])

    def test_concurrent_create_same_key_conflicts_instead_of_repointing(self) -> None:
        """并发创建同一 key：后来者必须 409，而不是把映射改写成自己的资源。

        这里直接驱动建路由的幂等登记路径：先注册 key → aid_A，再模拟第二个
        请求带着自己的新资源来登记同一 key。旧实现会静默把 resource_id 改成
        B，导致 A、B 两条文章都留在库里而映射只剩一条。
        """
        from app.services.idempotency import (
            IdempotencyConflict,
            find_created_resource_id,
            remember_created_resource,
        )

        db = self.SessionLocal()
        try:
            user = db.query(User).first()
            remember_created_resource(db, user, "article", "race-key", "aid-winner")
            db.commit()

            with self.assertRaises(IdempotencyConflict) as ctx:
                remember_created_resource(db, user, "article", "race-key", "aid-loser")
            db.rollback()

            self.assertEqual(ctx.exception.winner_resource_id, "aid-winner")
            self.assertEqual(ctx.exception.status_code, 409)

            # 映射仍然指向赢家，没有被改写。
            self.assertEqual(
                find_created_resource_id(db, user, "article", "race-key"), "aid-winner"
            )
        finally:
            db.close()

    def test_replay_after_delete_still_repoints_mapping(self) -> None:
        """原资源已删除时，同一 key 重建应当改写映射（不是并发冲突）。"""
        from app.services.idempotency import (
            find_created_resource_id,
            remember_created_resource,
        )

        db = self.SessionLocal()
        try:
            user = db.query(User).first()
            remember_created_resource(db, user, "article", "redo-key", "aid-old")
            db.commit()

            # 路由发现旧文章已删，于是重建并传入 replaced_resource_id。
            remember_created_resource(
                db, user, "article", "redo-key", "aid-new", replaced_resource_id="aid-old"
            )
            db.commit()

            self.assertEqual(
                find_created_resource_id(db, user, "article", "redo-key"), "aid-new"
            )
        finally:
            db.close()

    def test_stale_replacement_of_idempotency_mapping_conflicts(self) -> None:
        """陈旧重放不得覆盖已被先行重放改写过的映射。

        SQLite 忽略 FOR UPDATE，本用例断言的是条件 UPDATE 守卫：映射一旦
        离开被删除的旧资源，仍带着旧 replaced_resource_id 的落后请求匹配不到
        行，必须 409 并回传胜者 id，映射保持不变、输家新建资源随事务回滚。
        """
        from app.models.article import Article
        from app.services.idempotency import (
            IdempotencyConflict,
            find_created_resource_id,
            remember_created_resource,
        )

        db = self.SessionLocal()
        try:
            user = db.query(User).first()
            remember_created_resource(db, user, "article", "stale-key", "aid-deleted")
            db.commit()

            # 第一次重放：映射仍指向被删资源，替换合法。
            winner_article = Article(author_id=user.id, aid="aid-winner", title="赢家的文章")
            db.add(winner_article)
            remember_created_resource(
                db, user, "article", "stale-key", "aid-winner",
                replaced_resource_id="aid-deleted",
            )
            db.commit()

            # 第二个仍在途的陈旧重放仍以为映射指向 aid-deleted。它已经把自己的
            # 文章 flush 进库（真实路由就是这个时序：先建资源再登记映射），所以
            # 必须确认这一行**没有**留下——映射正确但库里多出重复资源，正是这个
            # 守卫要挡住的回归。
            loser_article = Article(author_id=user.id, aid="aid-loser", title="输家的重复文章")
            db.add(loser_article)
            db.flush()
            with self.assertRaises(IdempotencyConflict) as ctx:
                remember_created_resource(
                    db, user, "article", "stale-key", "aid-loser",
                    replaced_resource_id="aid-deleted",
                )
            db.rollback()

            self.assertEqual(ctx.exception.status_code, 409)
            self.assertEqual(ctx.exception.winner_resource_id, "aid-winner")

            # 映射没有被陈旧请求改写。
            self.assertEqual(
                find_created_resource_id(db, user, "article", "stale-key"), "aid-winner"
            )
            rows = db.execute(
                text("SELECT resource_id FROM idempotency_records WHERE idempotency_key = 'stale-key'")
            ).scalars().all()
            self.assertEqual(rows, ["aid-winner"])
        finally:
            db.close()

        # 换一个新 Session 读库（缓存里的那条永远看不到未提交的行）：输家的文章
        # 必须随事务一起丢弃，只剩赢家那一篇。
        verify = self.SessionLocal()
        try:
            aids = verify.execute(
                text("SELECT aid FROM articles WHERE aid IN ('aid-winner', 'aid-loser')")
            ).scalars().all()
            self.assertEqual(sorted(aids), ["aid-winner"])
        finally:
            verify.close()

    def test_concurrent_registration_of_same_key_is_not_a_500(self) -> None:
        """两个请求同时查空时，后落库者必须拿到 409 而不是唯一约束 500。

        SELECT ... FOR UPDATE 锁不住尚不存在的行，竞态最终落在
        uq_idempotency_records_user_key（user_id + idempotency_key）上。服务层要在
        SAVEPOINT 里提前 flush，把 IntegrityError 翻译成 IdempotencyConflict 并回传
        赢家 id，同时回滚输家这笔事务——它刚创建的资源必须一起丢弃。
        这里用「映射已提交，但输家的首次探测查空」复现该时序。
        """
        from app.models.idempotency_record import IdempotencyRecord
        from app.services.idempotency import (
            IdempotencyConflict,
            find_created_resource_id,
            remember_created_resource,
        )

        winner = self.SessionLocal()
        loser = self.SessionLocal()
        try:
            user = winner.query(User).first()
            remember_created_resource(winner, user, "article", "race-key", "aid-winner")
            winner.commit()

            loser_user = loser.query(User).first()
            real_query = loser.query
            state = {"intercepted": False}

            def stale_query(model):
                query = real_query(model)
                if model is IdempotencyRecord and not state["intercepted"]:
                    # 只让 remember_created_resource 的首次探测查空，
                    # 之后读赢家映射时回到真实视图。
                    state["intercepted"] = True
                    return query.filter(text("1 = 0"))
                return query

            with patch.object(loser, "query", side_effect=stale_query):
                with self.assertRaises(IdempotencyConflict) as ctx:
                    remember_created_resource(loser, loser_user, "article", "race-key", "aid-loser")
            loser.rollback()

            self.assertTrue(state["intercepted"], "未走到「查空后插入」的竞态路径")
            self.assertEqual(ctx.exception.status_code, 409)
            self.assertEqual(ctx.exception.winner_resource_id, "aid-winner")
            self.assertEqual(
                find_created_resource_id(loser, loser_user, "article", "race-key"), "aid-winner"
            )
            rows = loser.execute(
                text("SELECT resource_id FROM idempotency_records WHERE idempotency_key = 'race-key'")
            ).scalars().all()
            self.assertEqual(rows, ["aid-winner"])
        finally:
            winner.close()
            loser.close()

    def test_invalid_idempotency_key_is_rejected(self) -> None:
        resp = self.client.post(
            "/v1/articles",
            json=self._article_payload(),
            headers={"Idempotency-Key": "x" * 200},
        )
        self.assertEqual(resp.status_code, 400, msg=resp.text)

    def test_moment_comment_replays_same_key_to_original_comment(self) -> None:
        moment = self.client.post(
            "/v1/timeline",
            json={"content": "moment for comments"},
        )
        self.assertEqual(moment.status_code in (200, 201), True, msg=moment.text)
        mid = moment.json()["mid"]

        headers = {"Idempotency-Key": "key-comment-1"}
        first = self.client.post(
            f"/v1/timeline/{mid}/comments", json={"content": "nice"}, headers=headers
        )
        self.assertEqual(first.status_code in (200, 201), True, msg=first.text)
        cid = first.json()["cid"]

        replay = self.client.post(
            f"/v1/timeline/{mid}/comments",
            json={"content": "edited text"},
            headers=headers,
        )
        self.assertEqual(replay.status_code in (200, 201), True, msg=replay.text)
        self.assertEqual(replay.json()["cid"], cid)

    def test_article_comment_replays_via_shared_service(self) -> None:
        article = self.client.post(
            "/v1/articles", json=self._article_payload("Comment target")
        )
        self.assertEqual(article.status_code, 201, msg=article.text)
        aid = article.json()["aid"]

        headers = {"Idempotency-Key": "key-article-comment"}
        first = self.client.post(
            f"/v1/articles/{aid}/comments", json={"content": "great"}, headers=headers
        )
        self.assertEqual(first.status_code in (200, 201), True, msg=first.text)
        cid = first.json()["cid"]

        replay = self.client.post(
            f"/v1/articles/{aid}/comments",
            json={"content": "great"},
            headers=headers,
        )
        self.assertEqual(replay.status_code in (200, 201), True, msg=replay.text)
        self.assertEqual(replay.json()["cid"], cid)

    def test_status_endpoint_still_enabled_flag_untouched(self) -> None:
        # Guard against accidental coupling: the settings toggle is unrelated
        # to write idempotency.
        with patch.object(settings, "fcm_push_enabled", False):
            resp = self.client.get("/v1/push/status")
        self.assertEqual(resp.status_code, 200, msg=resp.text)


if __name__ == "__main__":
    unittest.main()
