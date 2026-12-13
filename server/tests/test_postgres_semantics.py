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

"""PostgreSQL 专属的并发语义回归（ci.yml 的 Server (PostgreSQL) job）。

其余用例都在**自己建的内存 SQLite** 上跑：它们不看 `DATABASE_URL`，所以只换个环境
变量并不能让它们在 PostgreSQL 上执行——那条 job 会绿，但验的仍然是 SQLite。本模块
反过来，只验 SQLite 根本表达不出来的东西：

* `SELECT ... FOR UPDATE`：SQLite 直接忽略，行锁是否真的挡住第二个写者无从证明；
* 唯一约束竞态在真库里的回滚范围：输家已 flush 的资源必须整笔丢弃；
* 生产路由里 `with_for_update(of=...)` 这种带 `OF` 的写法在 PG 上是否可用。

跑法由 `LOVE_REQUIRE_POSTGRES=1` 显式开启（ci.yml 的 PG job 设置），连接串只认
`LOVE_TEST_DATABASE_URL`：本模块每个用例都要 `TRUNCATE ... CASCADE`，拿应用库来跑
等于删数据，所以既不退回 `DATABASE_URL`，也拒绝两者指向同一个库。缺这个变量、连不上、
或者 engine 的 dialect 不是 postgresql，一律**报错**而不是跳过：宁可让 job 红，也不能
留下"PostgreSQL 已经验过了"的假结论。
"""

from __future__ import annotations

import os
import unittest
from unittest import mock

from fastapi import Response
from sqlalchemy import create_engine, exc as sqlalchemy_exc, make_url, text
from sqlalchemy.orm import Session, sessionmaker

import app.api.v1.articles as articles_module
from app.api.v1.articles import (
    create_article,
    delete_article,
    rollback_article_version,
    update_article,
)
from app.core.security import get_password_hash
from app.db.base import Base
from app.models.article import Article
from app.models.user import User, UserRole
from app.schemas.article import ArticleBlockCreateRequest, ArticleCreateRequest
from app.services.idempotency import IdempotencyConflict, remember_created_resource
from app.services.versioning import list_content_versions

# 只认这一个变量名。**故意不回退到 DATABASE_URL**：这些用例每个都要
# `TRUNCATE TABLE users RESTART IDENTITY CASCADE`，而 DATABASE_URL 在生产/本地开发里
# 指向的就是有真实数据的应用库。dialect 检查挡不住这种情况——"是 PostgreSQL"和
# "是专用测试库"是两回事，只有显式的测试库变量才能同时满足。
TEST_URL_ENV = "LOVE_TEST_DATABASE_URL"


def database_identity(raw: str) -> tuple | None:
    """把连接串折成"这是哪一台服务器上的哪一个库"。

    只比字符串相等是不够的：同一个库可以有 `postgresql://` 与 `postgresql+psycopg2://`
    两种驱动写法、可以多带 `?application_name=…` 之类的查询参数、主机名大小写与默认端口
    省略也都不影响指向。而这套用例每个都要 `TRUNCATE ... CASCADE`，一旦放行了"其实是同
    一个库"，删掉的就是应用数据。所以判据必须是解析后的 (驱动族, 主机, 端口, 库名)。
    """
    value = (raw or "").strip()
    if not value:
        return None
    try:
        url = make_url(value)
    except Exception:
        # 解析不了就退到"按字面比较"，绝不退到"认为它们不同"：认不出来时宁可拦住。
        return ("unparseable", value)
    host = (url.host or "localhost").lower()
    # 回环地址的几种写法指的是同一台机器上的同一个服务，写成不同样只是配置习惯，
    # 不能因此被当成"两个库"放行。
    if host in {"localhost", "127.0.0.1", "0.0.0.0", "::1"}:
        host = "localhost"
    port = url.port or (5432 if (url.drivername or "").startswith("postgresql") else None)
    database = (url.database or "").strip() or None
    return ((url.drivername or "").split("+")[0].lower(), host, port, database)


def same_database(left: str, right: str) -> bool:
    a = database_identity(left)
    b = database_identity(right)
    return a is not None and a == b


def postgres_url() -> str | None:
    value = os.environ.get(TEST_URL_ENV) or ""
    return value if value.startswith("postgresql") else None


class DatabaseIdentityTests(unittest.TestCase):
    """`same_database` 本身必须在**任何** job 里被验到。

    放在这里（而不是 PostgreSQLTestCase 的子类里）是有意的：判据写错的表现恰好是
    "PG job 静默地在应用库上跑起来"，而那个 job 只在设了 LOVE_REQUIRE_POSTGRES 时才
    执行用例。这条纯函数用例在默认的 SQLite job 里就会跑，写反了立刻红。
    """

    def test_driver_spelling_and_query_args_do_not_hide_the_same_database(self) -> None:
        app_url = "postgresql://lovejournal:pw@127.0.0.1:5432/loveblog"
        for variant in (
            "postgresql://lovejournal:pw@127.0.0.1:5432/loveblog",
            "postgresql+psycopg2://lovejournal:pw@127.0.0.1:5432/loveblog",
            "postgresql://lovejournal:pw@127.0.0.1:5432/loveblog?application_name=semantics",
            "postgresql://lovejournal:pw@localhost:5432/loveblog",  # 见下面 localhost 那条
        ):
            self.assertTrue(same_database(app_url, variant), variant)

    def test_omitted_default_port_is_the_same_database(self) -> None:
        self.assertTrue(
            same_database(
                "postgresql://u:p@db.internal:5432/loveblog",
                "postgresql+psycopg2://u:p@db.internal/loveblog?sslmode=require",
            )
        )

    def test_different_database_name_is_not_the_same(self) -> None:
        # CI 的两个库必须继续放行，否则 PG job 直接没法跑。
        self.assertFalse(
            same_database(
                "postgresql://lovejournal:pw@localhost:5432/loveblog",
                "postgresql://lovejournal:pw@localhost:5432/lovejournal_semantics",
            )
        )

    def test_different_host_is_not_the_same(self) -> None:
        self.assertFalse(
            same_database(
                "postgresql://u:p@db-one:5432/loveblog",
                "postgresql://u:p@db-two:5432/loveblog",
            )
        )

    def test_empty_or_unparseable_values_are_not_treated_as_a_match(self) -> None:
        # DATABASE_URL 没设时无从比较；解析不了的串按字面判，绝不判成"同库"。
        self.assertFalse(same_database("", "postgresql://u:p@h/loveblog"))
        self.assertFalse(same_database("not a url", "postgresql://u:p@h/loveblog"))
        self.assertTrue(same_database("not a url", "not a url"))


class PostgreSQLTestCase(unittest.TestCase):
    """每个用例前后清库：同一个 CI 数据库会顺序跑完整个套件。"""

    @classmethod
    def setUpClass(cls) -> None:
        if os.environ.get("LOVE_REQUIRE_POSTGRES") != "1":
            raise unittest.SkipTest(
                "PostgreSQL 语义回归只在 ci.yml 的 PostgreSQL job 里跑（需要 LOVE_REQUIRE_POSTGRES=1）"
            )
        url = postgres_url()
        if url is None:
            raise RuntimeError(
                f"LOVE_REQUIRE_POSTGRES=1 但环境里没有 postgresql 的 {TEST_URL_ENV}。"
                "本模块会 TRUNCATE ... CASCADE，只允许连专用测试库，"
                "不会退回去用 DATABASE_URL（那通常是有数据的应用库）"
            )
        if same_database(url, os.environ.get("DATABASE_URL") or ""):
            raise RuntimeError(
                f"{TEST_URL_ENV} 与 DATABASE_URL 指向同一个库（驱动写法、查询参数、默认端口"
                "的差异不影响这个判定）：清表会连应用数据一起删掉，请为这套语义回归单独建一个数据库"
            )
        cls.engine = create_engine(url, pool_pre_ping=True)
        if cls.engine.dialect.name != "postgresql":
            raise RuntimeError(
                f"期望 dialect=postgresql，实际拿到 {cls.engine.dialect.name}：用例会在错误的库上通过"
            )
        Base.metadata.create_all(bind=cls.engine)
        cls.SessionLocal = sessionmaker(
            bind=cls.engine, autoflush=False, autocommit=False, class_=Session
        )

    @classmethod
    def tearDownClass(cls) -> None:
        engine = getattr(cls, "engine", None)
        if engine is not None:
            engine.dispose()

    def setUp(self) -> None:
        self._truncate()
        self.db = self.SessionLocal()

    def tearDown(self) -> None:
        self.db.close()
        self._truncate()

    def _truncate(self) -> None:
        # `users` 是几乎所有表的引用起点，CASCADE 把连带表一起清空。
        with self.engine.begin() as conn:
            conn.execute(text("TRUNCATE TABLE users RESTART IDENTITY CASCADE"))

    def make_user(self, *, username: str, role: UserRole = UserRole.partner_a) -> User:
        user = User(
            username=username,
            nickname=username,
            role=role,
            password_hash=get_password_hash("abc12345"),
        )
        self.db.add(user)
        self.db.commit()
        self.db.refresh(user)
        return user

    def lock_timeout(self, session: Session, ms: int = 250) -> None:
        session.execute(text(f"SET LOCAL lock_timeout = '{ms}ms'"))


class RowLockTests(PostgreSQLTestCase):
    def test_article_row_lock_blocks_a_second_writer(self) -> None:
        # SQLite 忽略 FOR UPDATE，"两个写者会串行"这件事在 SQLite 上永远无法证明。
        # 生产代码靠这把锁把同一篇文章的写入排队（引用重建不能与版本推进交错），
        # 所以真库上必须看到第二个持锁者被挡住。
        user = self.make_user(username="lock_owner")
        article = Article(author_id=user.id, aid="aid-locked", title="锁内的文章")
        self.db.add(article)
        self.db.commit()

        first = self.SessionLocal()
        second = self.SessionLocal()
        try:
            held = (
                first.query(Article)
                .filter(Article.aid == "aid-locked")
                .with_for_update(of=Article)
                .first()
            )
            self.assertIsNotNone(held)

            self.lock_timeout(second)
            with self.assertRaises(sqlalchemy_exc.DBAPIError):
                (
                    second.query(Article)
                    .filter(Article.aid == "aid-locked")
                    .with_for_update(of=Article)
                    .first()
                )
            second.rollback()

            # 释放之后第二条才拿得到锁——这才是"串行"而不是"永远拿不到"。
            first.rollback()
            first.close()
            acquired = (
                second.query(Article)
                .filter(Article.aid == "aid-locked")
                .with_for_update(of=Article)
                .first()
            )
            self.assertIsNotNone(acquired)
            second.rollback()
        finally:
            # 两个会话都要在 finally 里关掉：断言一旦失败，first 的 FOR UPDATE 事务
            # 还挂着，tearDown 的 TRUNCATE 会一直等它（lock_timeout 只设在 second 上，
            # 拦不住这条），整个 job 直接卡死而不是报错。Session.close() 自带回滚。
            first.close()
            second.close()

    def test_update_article_runs_the_for_update_path_on_postgres(self) -> None:
        # 路由里的 `with_for_update(of=Article)` 带 `OF` 子句，SQLite 上等于没写；
        # PostgreSQL 会校验它引用的表是否出现在 FROM 里（对 OUTER JOIN 直接报错）。
        # 这条用例的作用就是"这段 SQL 在生产同款数据库上真的能执行"。
        user = self.make_user(username="lock_editor")
        created = create_article(
            payload=ArticleCreateRequest(
                title="锁下的文章",
                blocks=[ArticleBlockCreateRequest(content="第一段", sort_order=0)],
            ),
            db=self.db,
            current_user=user,
        )
        updated = update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="锁下的文章 v2",
                blocks=[ArticleBlockCreateRequest(content="第一段", sort_order=0)],
            ),
            db=self.db,
            current_user=user,
            response=Response(),
            if_match=str(created.version),
        )
        self.assertEqual(updated.title, "锁下的文章 v2")
        self.assertEqual([b.bid for b in updated.blocks], [b.bid for b in created.blocks])
        self.assertEqual(updated.version, created.version + 1)

    def test_rollback_holds_the_article_lock_through_reference_sync(self) -> None:
        # 回滚在"引用同步"这一刻仍必须持有文章行锁。sync_article_upload_references 按
        # 文章此刻的可见性给配图签发 public/private；回滚中间那次提交已经把锁交了，尾部
        # 重新加载若不重新加锁，并发的 PATCH 就能插在"读文章"与"引用落库"之间把内容改成
        # 私密，回滚随后按它读到的旧状态签发公开引用——文章私密、引用公开，媒体授权按
        # 公开放行。SQLite 上 FOR UPDATE 是空操作，这把锁有没有真的握住只能在真库里证明。
        user = self.make_user(username="lock_rollback")
        created = create_article(
            payload=ArticleCreateRequest(
                title="回滚用例的标题",
                blocks=[ArticleBlockCreateRequest(content="第一段", sort_order=0)],
            ),
            db=self.db,
            current_user=user,
        )
        update_article(
            aid=created.aid,
            payload=ArticleCreateRequest(
                title="回滚用例的标题 v2",
                blocks=[ArticleBlockCreateRequest(content="第一段", sort_order=0)],
            ),
            db=self.db,
            current_user=user,
            response=Response(),
            if_match=str(created.version),
        )
        versions = list_content_versions(self.db, content_type="article", content_id=created.aid)
        self.assertTrue(versions, "用例前提：创建/更新之后必须留有可回滚的版本")

        probe = self.SessionLocal()
        observed = []
        real_sync = articles_module.sync_article_upload_references

        def spy(db, article):
            self.lock_timeout(probe)
            try:
                (
                    probe.query(Article)
                    .filter(Article.aid == created.aid)
                    .with_for_update(of=Article)
                    .first()
                )
                observed.append("acquired")
            except sqlalchemy_exc.DBAPIError:
                # 拿不到锁 = 回滚这条事务正握着它，引用重建与并发改可见性是串行的。
                probe.rollback()
                observed.append("blocked")
            return real_sync(db, article)

        try:
            with mock.patch.object(articles_module, "sync_article_upload_references", spy):
                rollback_article_version(
                    aid=created.aid,
                    version=versions[0].version,
                    db=self.db,
                    current_user=user,
                )
        finally:
            probe.close()

        self.assertEqual(observed, ["blocked"], "引用同步期间文章行没有被锁住：并发改可见性可以给私密内容签发公开引用")

    def test_delete_holds_the_article_lock_through_reference_delete(self) -> None:
        # 删除路径的锁序必须和编辑路径一致：先锁文章，再动引用。编辑路径在引用同步前
        # 重新 `FOR UPDATE` 文章；删除若先删引用、再把 `deleted_at` 留到 commit 才写，
        # 两个请求就会反着拿这两把锁而成环（数据库中止其中一个，接口 500）。SQLite 上
        # FOR UPDATE 是空操作，环只能在这条 job 里验。
        user = self.make_user(username="lock_delete")
        created = create_article(
            payload=ArticleCreateRequest(
                title="删除用例的标题",
                blocks=[ArticleBlockCreateRequest(content="第一段", sort_order=0)],
            ),
            db=self.db,
            current_user=user,
        )

        probe = self.SessionLocal()
        observed = []
        real_delete = articles_module.delete_upload_references_for

        def spy(db, content_kind, content_id):
            self.lock_timeout(probe)
            try:
                (
                    probe.query(Article)
                    .filter(Article.aid == created.aid)
                    .with_for_update(of=Article)
                    .first()
                )
                observed.append("acquired")
            except sqlalchemy_exc.DBAPIError:
                # 拿不到锁 = 删除这条事务已握着文章行，锁序与编辑路径一致。
                observed.append("blocked")
            finally:
                # 立刻放掉探针自己的锁：它要是留着，会把删除事务随后的外键检查一起挡住，
                # 那是"探针挡路"而不是"删除握锁"。
                probe.rollback()
            return real_delete(db, content_kind, content_id)

        try:
            with mock.patch.object(articles_module, "delete_upload_references_for", spy):
                delete_article(aid=created.aid, db=self.db, current_user=user)
        finally:
            probe.close()

        self.assertEqual(observed, ["blocked"], "删除引用时文章行没有被锁住：与并发编辑的锁序相反，会成环")


class IdempotencyRaceTests(PostgreSQLTestCase):
    def test_conflicting_registration_rolls_back_the_loser_resource(self) -> None:
        # 两个会话同时"创建"同一把幂等键下的资源：输家已经把文章 flush 进库了，
        # 服务层必须把这次事务整体回滚，只留下赢家那一篇。SQLite 上这条只能证明
        # 映射没被改写；在真库里它能证明没有第二份内容落进 articles。
        from app.models.idempotency_record import IdempotencyRecord  # noqa: F401  (确保表已建)

        user = self.make_user(username="race_user")
        winner = self.SessionLocal()
        loser = self.SessionLocal()
        try:
            winner_user = winner.query(User).filter(User.id == user.id).first()
            winner.add(Article(author_id=winner_user.id, aid="aid-pg-winner", title="赢家"))
            remember_created_resource(winner, winner_user, "article", "pg-key", "aid-pg-winner")
            winner.commit()

            loser_user = loser.query(User).filter(User.id == user.id).first()
            loser.add(Article(author_id=loser_user.id, aid="aid-pg-loser", title="输家"))
            loser.flush()
            with self.assertRaises(IdempotencyConflict) as ctx:
                remember_created_resource(loser, loser_user, "article", "pg-key", "aid-pg-loser")
            loser.rollback()
            self.assertEqual(ctx.exception.winner_resource_id, "aid-pg-winner")
        finally:
            winner.close()
            loser.close()

        with self.engine.begin() as conn:
            aids = conn.execute(
                text("SELECT aid FROM articles WHERE aid IN ('aid-pg-winner', 'aid-pg-loser')")
            ).scalars().all()
            mapped = conn.execute(
                text("SELECT resource_id FROM idempotency_records WHERE idempotency_key = 'pg-key'")
            ).scalars().all()
        self.assertEqual(list(aids), ["aid-pg-winner"])
        self.assertEqual(list(mapped), ["aid-pg-winner"])


if __name__ == "__main__":
    unittest.main()
