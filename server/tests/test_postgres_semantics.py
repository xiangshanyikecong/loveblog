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

from fastapi import Response
from sqlalchemy import create_engine, exc as sqlalchemy_exc, text
from sqlalchemy.orm import Session, sessionmaker

from app.api.v1.articles import create_article, update_article
from app.core.security import get_password_hash
from app.db.base import Base
from app.models.article import Article
from app.models.user import User, UserRole
from app.schemas.article import ArticleBlockCreateRequest, ArticleCreateRequest
from app.services.idempotency import IdempotencyConflict, remember_created_resource

# 只认这一个变量名。**故意不回退到 DATABASE_URL**：这些用例每个都要
# `TRUNCATE TABLE users RESTART IDENTITY CASCADE`，而 DATABASE_URL 在生产/本地开发里
# 指向的就是有真实数据的应用库。dialect 检查挡不住这种情况——"是 PostgreSQL"和
# "是专用测试库"是两回事，只有显式的测试库变量才能同时满足。
TEST_URL_ENV = "LOVE_TEST_DATABASE_URL"


def postgres_url() -> str | None:
    value = os.environ.get(TEST_URL_ENV) or ""
    return value if value.startswith("postgresql") else None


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
        if url == (os.environ.get("DATABASE_URL") or "").strip():
            raise RuntimeError(
                f"{TEST_URL_ENV} 与 DATABASE_URL 指向同一个库：清表会连应用数据一起删掉，"
                "请为这套语义回归单独建一个数据库"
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
