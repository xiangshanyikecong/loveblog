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

from datetime import datetime, timezone

from fastapi import APIRouter, Depends, Header, HTTPException, Query, Request, Response, status
from sqlalchemy import func
from sqlalchemy.orm import Session, joinedload

from app.api.deps import can_co_edit, ensure_partner, get_current_user, get_optional_user
from app.core.i18n import get_message
from app.core.security import get_password_hash, verify_password
from app.db.session import get_db
from app.models.article import Article, ArticleBlock, ArticleStatus
from app.models.comment import CommentTargetType
from app.models.content_visibility import ContentVisibility
from app.models.user import User
from app.schemas.article import (
    ArticleCreateRequest,
    ArticleDetailResponse,
    ArticleListResponse,
    ArticleSummaryResponse,
    ArticleBlockResponse,
    ArticlePatchRequest,
)
from app.schemas.comment import CommentCreateRequest, CommentNodeResponse
from app.schemas.version import ContentVersionListResponse
from app.services.audit import write_audit_log
from app.services.comments import build_comment_tree, create_comment, get_comments_for_target
from app.services.content_access import grant_content_access, has_content_access
from app.services.idempotency import (
    find_created_resource_id,
    normalize_idempotency_key,
    remember_created_resource,
)
from app.services.upload_references import delete_upload_references_for, sync_article_upload_references
from app.services.versioning import (
    apply_article_snapshot,
    list_content_versions,
    record_article_version,
    version_to_response,
)
from app.services.visibility_policy import VisibilityPolicy


router = APIRouter(prefix="/articles", tags=["articles"])


def _password_hash_for_visibility(
    *,
    visibility: ContentVisibility,
    password: str | None,
    existing_hash: str | None = None,
) -> str | None:
    if visibility != ContentVisibility.password_protected:
        return existing_hash
    if password:
        return get_password_hash(password)
    if existing_hash:
        return existing_hash
    raise HTTPException(
        status_code=status.HTTP_400_BAD_REQUEST,
        detail="Password is required when visibility is password_protected",
    )


def _mask_if_encrypted(text: str | None, article: Article, user: User | None) -> str | None:
    return VisibilityPolicy.redact_if_encrypted(text, is_encrypted=article.is_encrypted, user=user)


def _block_to_response(block: ArticleBlock, article: Article, user: User | None) -> ArticleBlockResponse:
    content = block.content
    if article.is_encrypted and not VisibilityPolicy.can_reveal_encrypted(user):
        content = "加密内容，请登录后查看"

    return ArticleBlockResponse(
        bid=block.bid,
        block_type=block.block_type,
        content=content,
        sort_order=block.sort_order,
        author_uid=block.author.uid,
        author_nickname=block.author.nickname,
    )


def _collect_collaborator_uids(article: Article) -> list[str]:
    """Return unique uids of everyone credited on this article *as it stands now*.

    Membership is defined by **current state**, not by history:

    * the article's author is always included so the UI can render their
      avatar even if they never edited after the first publish;
    * a block belongs to the user who last wrote its text — ``update_article``
      only keeps the previous author when the content and type are unchanged
      (see the ``unchanged`` check there), so a partner who rewrites a block
      takes that block's authorship.

    Consequence, and it is intended: if a partner rewrites *every* block, the
    original author still appears (as the article author), but a third party
    whose only contribution was a block that has since been rewritten drops
    off the list. This list answers "who is credited now", not "who ever
    touched this". The durable per-block audit trail lives in ``article_versions``
    snapshots, which keep each block's ``author_id`` at the time of saving.
    """
    uids: set[str] = set()
    if article.author is not None:
        uids.add(article.author.uid)
    for block in article.blocks:
        if block.author is not None:
            uids.add(block.author.uid)
    return sorted(uids)


def _article_to_summary(article: Article, user: User | None) -> ArticleSummaryResponse:
    excerpt = _mask_if_encrypted(article.excerpt, article, user)

    return ArticleSummaryResponse(
        aid=article.aid,
        title=article.title,
        excerpt=excerpt,
        cover_url=_mask_if_encrypted(article.cover_url, article, user),
        status=article.status,
        is_encrypted=article.is_encrypted,
        is_co_created=article.is_co_created,
        partner_can_edit=article.partner_can_edit,
        visibility=article.visibility,
        requires_password=(
            article.password_hash is not None
            and article.visibility == ContentVisibility.password_protected
        ),
        tags=article.tags or [],
        version=article.version,
        author_uid=article.author.uid,
        author_nickname=article.author.nickname,
        published_at=article.published_at,
        created_at=article.created_at,
        collaborator_uids=_collect_collaborator_uids(article),
    )


def _article_to_detail(article: Article, user: User | None, db: Session) -> ArticleDetailResponse:
    summary = _article_to_summary(article, user)
    blocks = [_block_to_response(item, article, user) for item in article.blocks]

    # 获取评论
    comments = get_comments_for_target(db, CommentTargetType.article, article.aid)
    comment_tree = build_comment_tree(comments)

    return ArticleDetailResponse(
        **summary.model_dump(),
        blocks=blocks,
        comments=comment_tree,
    )


def _parse_if_match(if_match: str | None) -> int | None:
    """Parse an ``If-Match`` header value into a version int.

    Accepts either a bare integer (``"If-Match: 5"``) or a quoted ETag
    (``'If-Match: "5"'``). Returns ``None`` when the header is absent, blank,
    malformed, or non-positive — in which case the caller should treat the
    request as an unconditional write.
    """
    if not if_match:
        return None
    raw = if_match.strip().strip('"').strip("'")
    if not raw:
        return None
    try:
        parsed = int(raw)
    except ValueError:
        return None
    return parsed if parsed > 0 else None


def _ensure_if_match(article: Article, if_match: str | None) -> None:
    """Raise 409 when the client sent ``If-Match`` that no longer matches.

    This is a lightweight optimistic-concurrency guard so two partners editing
    the same article at the same time don't silently clobber each other. If
    the client didn't send ``If-Match`` at all we don't enforce it — the
    request is treated as "last write wins" so older integrations keep
    working.
    """
    expected = _parse_if_match(if_match)
    if expected is None:
        return
    if expected != article.version:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail={
                "code": "article_version_conflict",
                "message": get_message("error.article_version_conflict"),
                "current_version": article.version,
                "expected_version": expected,
            },
        )


@router.post("", response_model=ArticleDetailResponse, status_code=status.HTTP_201_CREATED)
def create_article(
    payload: ArticleCreateRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
    idempotency_key: str | None = Header(default=None, alias="Idempotency-Key"),
) -> ArticleDetailResponse:
    ensure_partner(current_user)

    # Offline write-queue replays: return the article created under this key
    # instead of duplicating it (see app/services/idempotency.py).
    idempotency_key = normalize_idempotency_key(idempotency_key)
    if idempotency_key is not None:
        existing_aid = find_created_resource_id(db, current_user, "article", idempotency_key)
        if existing_aid is not None:
            # with_for_update：重放会重建上传引用，而引用行带有 visibility /
            # status / is_encrypted 快照（媒体端点按它鉴权）。若这里读到旧值、
            # 期间并发的 PATCH 已把文章改成私密并写入私密引用，本次重建会用
            # 公开的陈旧快照覆盖回去，造成越权可读。锁住文章行让两者串行。
            existing_locked = (
                db.query(Article)
                .filter(Article.aid == existing_aid, Article.deleted_at.is_(None))
                .with_for_update()
                .first()
            )
            if existing_locked is not None:
                # 关联数据在锁内加载：引用重建要读取 blocks 的内容来推导文件
                # 路径，必须在持有行锁时读到最新版本。
                db.refresh(existing_locked, attribute_names=["author", "blocks"])
                # 首次创建时引用同步发生在第二个事务里：若它或第二次 commit
                # 失败，文章已落库但 UploadReference 仍停留在 pending。客户端
                # 用同一个 key 重放时会走到这里，若直接返回就再也不会补同步，
                # 宽限期后孤儿清理会删掉这些媒体。这里幂等地重建一次引用。
                sync_article_upload_references(db, existing_locked)
                db.commit()
                return _article_to_detail(existing_locked, current_user, db)

    password_hash = _password_hash_for_visibility(
        visibility=payload.visibility,
        password=payload.password,
    )

    article = Article(
        author_id=current_user.id,
        title=payload.title,
        excerpt=payload.excerpt,
        status=payload.status,
        is_encrypted=payload.is_encrypted,
        is_co_created=payload.is_co_created,
        partner_can_edit=payload.partner_can_edit,
        visibility=payload.visibility,
        password_hash=password_hash,
        cover_url=payload.cover_url,
        tags=payload.tags,
        published_at=datetime.now(timezone.utc) if payload.status == ArticleStatus.published else None,
    )
    db.add(article)
    db.flush()
    if idempotency_key is not None:
        # Same transaction as the article row: the record only exists if the
        # creation does, so replays can never observe a dangling reference.
        # replaced_resource_id is set only when the lookup above found a
        # mapping whose article had been deleted (existing_aid but no row);
        # without it a mapping appearing now means a concurrent create won.
        remember_created_resource(
            db,
            current_user,
            "article",
            idempotency_key,
            article.aid,
            replaced_resource_id=existing_aid,
        )

    blocks: list[ArticleBlock] = []
    for item in payload.blocks:
        blocks.append(
            ArticleBlock(
                article_id=article.id,
                author_id=current_user.id,
                block_type=item.block_type,
                content=item.content,
                sort_order=item.sort_order,
            )
        )
    db.add_all(blocks)
    db.commit()

    article = (
        db.query(Article)
        .options(joinedload(Article.author), joinedload(Article.blocks).joinedload(ArticleBlock.author))
        .filter(Article.id == article.id, Article.deleted_at.is_(None))
        .first()
    )
    sync_article_upload_references(db, article)
    db.commit()
    response = _article_to_detail(article, current_user, db)
    record_article_version(db, article, current_user, "created")
    write_audit_log(
        db,
        action="article.create",
        actor=current_user,
        resource_type="article",
        resource_id=article.aid,
        resource_name=article.title,
        detail={
            "status": article.status.value,
            "is_encrypted": article.is_encrypted,
            "is_co_created": article.is_co_created,
            "visibility": article.visibility.value,
            "block_count": len(article.blocks),
        },
    )
    return response


@router.get("", response_model=ArticleListResponse)
def list_articles(
    only_published: bool = Query(default=True),
    page: int = Query(default=1, ge=1),
    page_size: int | None = Query(default=None, ge=1, le=200),
    db: Session = Depends(get_db),
    current_user: User | None = Depends(get_optional_user),
) -> ArticleListResponse:
    filters = [Article.deleted_at.is_(None), VisibilityPolicy.article_query_filter(current_user)]
    if only_published:
        filters.append(Article.status == ArticleStatus.published)

    query = (
        db.query(Article)
        .options(
            # _article_to_summary walks blocks and block authors to collect
            # collaborator uids; without preloading this is N+1 per article.
            joinedload(Article.author),
            joinedload(Article.blocks).joinedload(ArticleBlock.author),
        )
        .filter(*filters)
        .order_by(Article.created_at.desc())
    )

    if page_size is not None:
        total = db.query(func.count(Article.id)).filter(*filters).scalar() or 0
        items = query.offset((page - 1) * page_size).limit(page_size).all()
    else:
        items = query.all()
        total = len(items)

    return ArticleListResponse(
        items=[_article_to_summary(item, current_user) for item in items],
        total=total,
    )


@router.get("/{aid}", response_model=ArticleDetailResponse)
def get_article(
    aid: str,
    request: Request,
    response: Response,
    content_password: str | None = Header(default=None, alias="X-Content-Password"),
    db: Session = Depends(get_db),
    current_user: User | None = Depends(get_optional_user),
) -> ArticleDetailResponse:
    article = (
        db.query(Article)
        .options(joinedload(Article.author), joinedload(Article.blocks).joinedload(ArticleBlock.author))
        .filter(Article.aid == aid, Article.deleted_at.is_(None))
        .first()
    )
    if article is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Article not found")

    # 检查密码保护
    password_verified = has_content_access(
        request,
        content_kind="article",
        content_id=article.id,
        password_hash=article.password_hash,
    )
    password_granted_now = False
    if article.visibility == ContentVisibility.password_protected and article.password_hash:
        # 伴侣和作者可以直接访问
        if not (
            VisibilityPolicy.is_partner(current_user)
            or VisibilityPolicy.is_owner(current_user, owner_id=article.author_id)
        ):
            if not password_verified and not content_password:
                raise HTTPException(
                    status_code=status.HTTP_401_UNAUTHORIZED,
                    detail="Password required for this content"
                )
            if not password_verified and not verify_password(content_password or "", article.password_hash):
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Incorrect password"
                )
            if not password_verified:
                grant_content_access(
                    response,
                    request,
                    content_kind="article",
                    content_id=article.id,
                    password_hash=article.password_hash,
                )
                password_verified = True
                password_granted_now = True

    if not VisibilityPolicy.can_view_article(article, current_user, password_verified=password_verified):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="No permission to view article")

    # Expose the article's current version as an ETag so clients that send
    # `If-Match` on subsequent writes can detect mid-air collisions with
    # co-editing partners without having to track the version themselves.
    response.headers["ETag"] = f'"{article.version}"'
    result = _article_to_detail(article, current_user, db)
    if password_granted_now:
        write_audit_log(
            db,
            action="content.access",
            actor=current_user,
            resource_type="article",
            resource_id=article.aid,
            resource_name=article.title,
            detail={"method": "content_password"},
        )
    return result


@router.put("/{aid}", response_model=ArticleDetailResponse)
def update_article(
    aid: str,
    payload: ArticleCreateRequest,
    response: Response,
    if_match: str | None = Header(default=None, alias="If-Match"),
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> ArticleDetailResponse:
    # with_for_update：修改正文会改写 visibility / status 等字段，而上传引用的
    # 可见性快照随后由 sync_article_upload_references 写入。幂等重放路径也会
    # 重建引用，两边需要串行，否则会用陈旧的可见性覆盖对方的结果（例如把已
    # 改为私密的文章引用写回公开）。
    #
    # 锁只加在 articles 这一张表上：带 joinedload 时 SQLAlchemy 的
    # with_for_update() 会对所有被 JOIN 的表（users / article_blocks）一起
    # 加锁，PostgreSQL 下会因外连接锁而报错，也把无关行拖进锁等待。因此先
    # 裸查加锁，再单独取关联数据。
    article = (
        db.query(Article)
        .filter(Article.aid == aid, Article.deleted_at.is_(None))
        .with_for_update(of=Article)
        .first()
    )
    if article is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Article not found")
    # 关联数据在拿到行锁之后再加载，供后续权限判断与响应构建使用。
    db.refresh(article, attribute_names=["author", "blocks"])

    if not can_co_edit(article.author.uid, article.partner_can_edit, current_user):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="No permission to edit article")

    _ensure_if_match(article, if_match)
    record_article_version(db, article, current_user, "before update")
    article.title = payload.title
    article.excerpt = payload.excerpt
    article.status = payload.status
    article.is_encrypted = payload.is_encrypted
    article.is_co_created = payload.is_co_created
    article.partner_can_edit = payload.partner_can_edit
    article.visibility = payload.visibility
    article.password_hash = _password_hash_for_visibility(
        visibility=payload.visibility,
        password=payload.password,
        existing_hash=article.password_hash,
    )
    article.cover_url = payload.cover_url
    article.tags = payload.tags
    if payload.status == ArticleStatus.published and article.published_at is None:
        article.published_at = datetime.now(timezone.utc)
    article.version += 1

    # 删之前先把旧段落抄下来。全量重写走的是"整表删除 + 重新插入"，删完之后
    # `article.blocks` 只是还没刷新的旧集合，靠它认段落等于依赖 Session 的缓存时机；
    # 显式快照一份，后面的 bid 复用与作者归属都读这份副本。
    previous_blocks = [
        {
            "bid": block.bid,
            "author_id": block.author_id,
            "block_type": block.block_type,
            "content": block.content,
        }
        for block in article.blocks
    ]
    # `synchronize_session="fetch"`：旧段落对象若继续留在 Session 的 identity map 里，
    # 下面按 §5.2 认领回来的 bid 会与那个"已删但还认得"的 ORM 对象撞同一主键，
    # flush 时 SQLAlchemy 只能替换身份映射并发 SAWarning（`Identity map already had an
    # identity for …`）。撞上的那段还可能是某个已加载关系里正在被引用的旧对象，行为
    # 取决于 Session 的过期时机——不如删干净，让这次重写只有新行。
    db.query(ArticleBlock).filter(
        ArticleBlock.article_id == article.id
    ).delete(synchronize_session="fetch")
    is_partner_edit = article.author_id != current_user.id
    reused_bids: set[str] = set()
    # 请求里显式回传的 bid 先"预留"出来：内容回退匹配不能把这些旧段落抢走。
    # 否则同一次 PUT 里"不带 bid 的重复块"排在前面时，会先按内容吃掉 X，紧跟其后
    # 那个 bid=X 的修改块只能另领新标识——客户端手里指向 X 的锚点就漂到了前一块。
    explicit_bids = {item.bid for item in payload.blocks if item.bid}
    reserved_bids = {b["bid"] for b in previous_blocks if b["bid"] in explicit_bids}
    for item in payload.blocks:
        # Preserve the original block's author only when the text is unchanged:
        # comparing by `bid` keeps a stable authorship trail across full-document
        # rewrites, but a matched bid whose content actually changed was written
        # by the current user, so the edit must be attributed to them — otherwise
        # a partner editing the other's paragraph stays invisible in
        # collaborator_uids.
        existing = next(
            (b for b in previous_blocks if b["bid"] == item.bid), None
        ) if item.bid else None
        if existing is None:
            # 不带 bid 的客户端（Web 编辑器把段落拍平成 markdown 再提交，手里根本没有
            # bid）也要保住作者署名：按"内容 + 类型"在本篇旧段落里找一条还没被认领过
            # 的，命中即视为未改动，沿用原作者与 bid。只有逐字相同才算——改过内容的段落
            # 无从与旧行对应，宁可归给当前编辑者，也不能把别人的署名猜出来。
            existing = next(
                (
                    b
                    for b in previous_blocks
                    if b["bid"] not in reused_bids
                    and b["bid"] not in reserved_bids
                    and b["content"] == item.content
                    and b["block_type"] == item.block_type
                ),
                None,
            )
        # 能不能认领这条旧段落，只看"它属于本篇且这次还没被认领过"。署名跟着认领走：
        # 同一个 bid 被重复回传两次时，只有第一块真的继承了旧段落，第二块拿到的是新
        # 标识，也就不能冒充旧段落的作者（否则伴侣的署名会被复制到凭空多出来的块上）。
        claimable = existing is not None and existing["bid"] not in reused_bids
        unchanged = (
            existing is not None
            and existing["content"] == item.content
            and existing["block_type"] == item.block_type
        )
        block_author_id = existing["author_id"] if unchanged and claimable else current_user.id
        block = ArticleBlock(
            article_id=article.id,
            author_id=block_author_id,
            block_type=item.block_type,
            content=item.content,
            sort_order=item.sort_order,
        )
        # bid 也认回来（§5.2 的客户端段落对齐）：每保存一次就换一批新 bid，
        # 客户端手里那份"哪一段是谁的、锚点在哪"每写一次就全废——离线草稿对齐、
        # 协作高亮都会错位，段落的历史标识根本不存在。只有**属于本篇且此前没被
        # 复用过的** bid 才保留：payload 里重复的 bid 会撞 unique 约束，而别篇
        # 文章的 bid（客户端缓存错了、或伪造）在本篇没有对应行，认回去等于把
        # 全局唯一的标识搬到另一篇上。
        if claimable:
            block.bid = existing["bid"]
            reused_bids.add(existing["bid"])
        db.add(block)

    # A partner actually writing content turns the article into a co-creation
    # regardless of the payload flag, so we don't silently lose the audit
    # trail of who contributed. The original author can still flip it off
    # later via PATCH if they really want to.
    if is_partner_edit and not article.is_co_created:
        article.is_co_created = True

    db.commit()

    # 中间那次提交已经把行锁交出去了，重新锁一次再同步引用，才真的做到"引用与可见性
    # 串行"：否则并发的 PATCH 可以插在"重新加载文章"与"引用落库"之间改可见性，这条
    # 路径就会按它读到的旧状态签发公开/私有引用（回滚路径同理由）。
    article = (
        db.query(Article)
        .filter(Article.id == article.id, Article.deleted_at.is_(None))
        .with_for_update(of=Article)
        .first()
    )
    if article is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Article not found")
    db.refresh(article, attribute_names=["author", "blocks"])
    sync_article_upload_references(db, article)
    db.commit()
    record_article_version(db, article, current_user, "updated")
    db.commit()
    response.headers["ETag"] = f'"{article.version}"'
    return _article_to_detail(article, current_user, db)


@router.patch("/{aid}", response_model=ArticleDetailResponse)
def patch_article(
    aid: str,
    payload: ArticlePatchRequest,
    response: Response,
    if_match: str | None = Header(default=None, alias="If-Match"),
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> ArticleDetailResponse:
    # 同 update_article：PATCH 也可能改 visibility / status，需与引用重建串行。
    # 锁同样只落在 articles 表上（理由见 update_article）。
    article = (
        db.query(Article)
        .filter(Article.aid == aid, Article.deleted_at.is_(None))
        .with_for_update(of=Article)
        .first()
    )
    if article is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Article not found")
    db.refresh(article, attribute_names=["author", "blocks"])

    if not can_co_edit(article.author.uid, article.partner_can_edit, current_user):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="No permission to edit article")

    _ensure_if_match(article, if_match)
    record_article_version(db, article, current_user, "before patch")
    update_data = payload.model_dump(exclude_unset=True)
    if "title" in update_data:
        article.title = update_data["title"]
    if "excerpt" in update_data:
        article.excerpt = update_data["excerpt"]
    if "status" in update_data:
        new_status = update_data["status"]
        article.status = new_status
        if new_status == ArticleStatus.published and article.published_at is None:
            article.published_at = datetime.now(timezone.utc)
    if "is_encrypted" in update_data:
        article.is_encrypted = update_data["is_encrypted"]
    if "is_co_created" in update_data:
        article.is_co_created = update_data["is_co_created"]
    if "partner_can_edit" in update_data:
        article.partner_can_edit = update_data["partner_can_edit"]
    if "visibility" in update_data:
        article.visibility = update_data["visibility"]
    if "password" in update_data:
        # 处理密码更新
        password_value = update_data["password"]
        if password_value == "":
            # 空字符串表示清除密码
            article.password_hash = None
        elif password_value:
            # 设置新密码
            article.password_hash = get_password_hash(password_value)
    if "cover_url" in update_data:
        article.cover_url = update_data["cover_url"]
    if "tags" in update_data:
        article.tags = update_data["tags"]
    if article.visibility == ContentVisibility.password_protected and not article.password_hash:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Password is required when visibility is password_protected",
        )
    article.version += 1

    db.commit()
    # 同 update_article 的尾部：中间提交已放行锁，重新加锁再同步引用，才挡住
    # "PATCH 与回滚/PUT 并发改可见性"时引用签错密级的那个窗口。
    article = (
        db.query(Article)
        .filter(Article.id == article.id, Article.deleted_at.is_(None))
        .with_for_update(of=Article)
        .first()
    )
    if article is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Article not found")
    db.refresh(article, attribute_names=["author", "blocks"])
    sync_article_upload_references(db, article)
    db.commit()
    record_article_version(db, article, current_user, "patched")
    db.commit()
    response.headers["ETag"] = f'"{article.version}"'
    return _article_to_detail(article, current_user, db)


@router.get("/{aid}/versions", response_model=ContentVersionListResponse)
def list_article_versions(
    aid: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> ContentVersionListResponse:
    article = (
        db.query(Article)
        .options(joinedload(Article.author), joinedload(Article.blocks).joinedload(ArticleBlock.author))
        .filter(Article.aid == aid, Article.deleted_at.is_(None))
        .first()
    )
    if article is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Article not found")
    if not can_co_edit(article.author.uid, article.partner_can_edit, current_user):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="No permission to view article history")

    # Pure read: version rows are written by the update/rollback paths. A GET
    # must not append a "current snapshot" row — re-opening this view (or a
    # crawler with a session) would grow the versions table on every request.
    versions = list_content_versions(db, content_type="article", content_id=aid)
    return ContentVersionListResponse(
        items=[version_to_response(item) for item in versions],
        total=len(versions),
    )


@router.post("/{aid}/versions/{version}/rollback", response_model=ArticleDetailResponse)
def rollback_article_version(
    aid: str,
    version: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> ArticleDetailResponse:
    # 与 PUT/PATCH 同一套串行约定：先只锁 articles 这一行（带 joinedload 直接
    # with_for_update 会把 JOIN 出来的 users/article_blocks 一起锁，PG 下外连接锁
    # 直接报错），拿到锁之后再加载关联数据。回滚会把快照里的可见性写回文章，随后
    # sync_article_upload_references 按这份可见性给配图签发 public/private 引用；
    # 不锁行时并发的 PATCH 可以插在"读文章"与"引用落库"之间把内容改成私密，回滚
    # 仍按它读到的旧状态签公开引用——文章私密、引用公开，媒体授权就按公开放行了。
    article = (
        db.query(Article)
        .filter(Article.aid == aid, Article.deleted_at.is_(None))
        .with_for_update(of=Article)
        .first()
    )
    if article is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Article not found")
    db.refresh(article, attribute_names=["author", "blocks"])
    if not can_co_edit(article.author.uid, article.partner_can_edit, current_user):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="No permission to rollback article")

    record_article_version(db, article, current_user, "before rollback")
    target = next(
        (item for item in list_content_versions(db, content_type="article", content_id=aid) if item.version == version),
        None,
    )
    if target is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Version not found")

    apply_article_snapshot(db, article, target.snapshot, current_user)
    db.commit()

    # 上面那次提交把行锁一起交了，所以这里要重新锁一次再同步引用：中间提交与引用落库
    # 之间同样是并发窗口（PATCH 在这个间隙改成私限时，不重新加锁就会按回滚时的旧状态
    # 签发公开引用）。锁一直持有到下面的 commit，与 PUT 的尾部同步保持一致。
    article = (
        db.query(Article)
        .filter(Article.id == article.id, Article.deleted_at.is_(None))
        .with_for_update(of=Article)
        .first()
    )
    if article is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Article not found")
    db.refresh(article, attribute_names=["author", "blocks"])
    # 回滚同样会改可见性/密码/封面，所以配图引用必须跟 PUT 走同一条同步路径。
    # 少了这一步，从"公开"版本回滚到"私密"版本时，封面的上传引用还停在 public，
    # /uploads 的缓存判定就会给一张已经不再公开的图签上公开缓存证明。
    sync_article_upload_references(db, article)
    db.commit()
    record_article_version(db, article, current_user, f"rollback to v{version}")
    write_audit_log(
        db,
        action="article.rollback",
        actor=current_user,
        resource_type="article",
        resource_id=article.aid,
        resource_name=article.title,
        detail={"target_version": version, "new_version": article.version},
    )
    return _article_to_detail(article, current_user, db)


@router.delete("/{aid}", status_code=status.HTTP_204_NO_CONTENT, response_model=None)
def delete_article(
    aid: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> None:
    # 锁序必须和 update/patch/rollback 一致：**先锁文章，再动引用**。删除路径里
    # `article.deleted_at` 只是 ORM 属性改动，真正写库要等到 commit，所以若这里不加锁，
    # 并发的编辑会先锁文章再去删引用，而这里先删引用再提交文章，两把锁反着拿就会成环，
    # 数据库只能中止其中一个事务（接口表现为 500）。
    article = (
        db.query(Article)
        .filter(Article.aid == aid, Article.deleted_at.is_(None))
        .with_for_update(of=Article)
        .first()
    )
    if article is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Article not found")

    if not can_co_edit(article.author.uid, article.partner_can_edit, current_user):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="No permission to delete article")

    article.deleted_at = datetime.now(timezone.utc)
    delete_upload_references_for(db, "article", article.id)
    deleted_aid = article.aid
    deleted_title = article.title
    db.commit()
    write_audit_log(
        db,
        action="article.delete",
        actor=current_user,
        resource_type="article",
        resource_id=deleted_aid,
        resource_name=deleted_title,
    )


@router.post("/{aid}/comments", response_model=CommentNodeResponse, status_code=status.HTTP_201_CREATED)
def create_article_comment(
    aid: str,
    payload: CommentCreateRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
    idempotency_key: str | None = Header(default=None, alias="Idempotency-Key"),
) -> CommentNodeResponse:
    """为文章创建评论"""
    return create_comment(
        db,
        CommentTargetType.article,
        aid,
        payload,
        current_user,
        idempotency_key=normalize_idempotency_key(idempotency_key),
    )
