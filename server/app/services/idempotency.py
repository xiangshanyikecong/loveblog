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

"""Create-idempotency for offline client write queues.

When an offline outbox replays a creation request whose first attempt
actually reached the server (the 2xx was lost in transit), the server must
return the originally created resource instead of duplicating it. Routes
validate the ``Idempotency-Key`` header, look the key up in the
``idempotency_records`` table, and — on a miss — remember the created
resource afterwards.

Moment/CheckIn/Chat messages keep their own ``client_idempotency_key``
columns (pre-existing); this registry covers resources that have no such
column, starting with articles and comments.
"""

from fastapi import HTTPException, status
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.models.idempotency_record import IdempotencyRecord
from app.models.user import User

MAX_IDEMPOTENCY_KEY_LENGTH = 128


class IdempotencyConflict(HTTPException):
    """Two concurrent creates raced on the same key; this caller lost.

    Raised instead of letting the loser silently re-point the mapping, which
    would leave both resources committed. ``winner_resource_id`` is the
    resource the winning request registered, so the client can refetch it.

    Surfaces as 409 with a machine-readable ``code``: the loser's own row is
    still uncommitted at this point (the caller raised before its commit), so
    the transaction rolls back and no duplicate is persisted.
    """

    def __init__(self, resource_type: str, idempotency_key: str, winner_resource_id: str | None = None) -> None:
        super().__init__(
            status_code=status.HTTP_409_CONFLICT,
            detail={
                "code": "idempotency_conflict",
                "resource_type": resource_type,
                "resource_id": winner_resource_id,
                "message": "Concurrent create under the same Idempotency-Key; refetch the existing resource.",
            },
        )
        self.resource_type = resource_type
        self.idempotency_key = idempotency_key
        self.winner_resource_id = winner_resource_id


def normalize_idempotency_key(raw: object) -> str | None:
    """Validate a raw ``Idempotency-Key`` header value.

    Returns the stripped key, or ``None`` when the header is absent. Raises
    400 for blank/oversized keys — same contract as the chat routes so all
    idempotent endpoints behave identically.
    """
    if raw is None or not isinstance(raw, str):
        return None
    key = raw.strip()
    if not key:
        return None
    if len(key) > MAX_IDEMPOTENCY_KEY_LENGTH:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid Idempotency-Key",
        )
    return key


def find_created_resource_id(
    db: Session,
    user: User,
    resource_type: str,
    idempotency_key: str,
) -> str | None:
    """Return the resource id previously created under this key, if any."""
    record = (
        db.query(IdempotencyRecord)
        .filter(
            IdempotencyRecord.user_id == user.id,
            IdempotencyRecord.idempotency_key == idempotency_key,
            IdempotencyRecord.resource_type == resource_type,
        )
        .first()
    )
    return record.resource_id if record else None


def remember_created_resource(
    db: Session,
    user: User,
    resource_type: str,
    idempotency_key: str,
    resource_id: str,
    *,
    replaced_resource_id: str | None = None,
) -> None:
    """Record the key → resource mapping for a freshly created resource.

    Two cases reach the "record already exists" branch, and they must be told
    apart:

    * **Replay after the original was deleted.** The route found the mapping,
      saw the referenced resource no longer exists (so it passed
      ``replaced_resource_id``), and created a fresh row. Re-pointing the
      mapping is correct: later replays still converge on one resource.
    * **Concurrent creation.** Two requests missed the initial lookup and both
      created a row. Neither passes ``replaced_resource_id``, so silently
      re-pointing would leave *both* resources committed while the mapping
      forgets one of them.

    The second case raises :class:`IdempotencyConflict` carrying the winner's
    id, so the route can drop its own row and return the winner instead of
    committing a duplicate.

    A replacement (``replaced_resource_id`` set) is additionally conditional:
    the mapping row is locked with ``FOR UPDATE`` and re-pointed with an
    ``UPDATE ... WHERE resource_id = <replaced>`` guard. If a competing replay
    already moved the mapping off the deleted resource, the guard matches no
    row and this request raises :class:`IdempotencyConflict` with the current
    (winning) id instead of silently re-pointing the winner's mapping; the
    caller's freshly created resource rolls back with its transaction.
    """
    record = (
        db.query(IdempotencyRecord)
        .filter(
            IdempotencyRecord.user_id == user.id,
            IdempotencyRecord.idempotency_key == idempotency_key,
            IdempotencyRecord.resource_type == resource_type,
        )
        .with_for_update()
        .first()
    )
    if record is not None:
        if replaced_resource_id is None:
            # Another request registered this key while we were creating — it
            # won the race and its resource is the canonical one.
            raise IdempotencyConflict(resource_type, idempotency_key, record.resource_id)
        # Stale-replacement guard: the conditional UPDATE only re-points the
        # mapping while it still references the resource we believe was
        # deleted. SQLite ignores FOR UPDATE (tests), but this single
        # statement stays atomic there too; PostgreSQL serializes on the lock.
        replaced = (
            db.query(IdempotencyRecord)
            .filter(
                IdempotencyRecord.id == record.id,
                IdempotencyRecord.resource_id == replaced_resource_id,
            )
            .update({IdempotencyRecord.resource_id: resource_id})
        )
        if replaced == 0:
            # The mapping no longer points at replaced_resource_id: another
            # replay already replaced it, and its resource is the winner.
            # Raising before the caller's commit discards the loser's freshly
            # created resource together with its transaction.
            current_resource_id = (
                db.query(IdempotencyRecord.resource_id)
                .filter(IdempotencyRecord.id == record.id)
                .scalar()
            )
            raise IdempotencyConflict(resource_type, idempotency_key, current_resource_id)
        return
    db.add(
        IdempotencyRecord(
            user_id=user.id,
            idempotency_key=idempotency_key,
            resource_type=resource_type,
            resource_id=resource_id,
        )
    )
    try:
        # 落盘放在独立的 SAVEPOINT 里。SELECT ... FOR UPDATE 锁不住「尚不存在
        # 的行」，两个并发请求会同时查空、各自建资源，然后在
        # uq_idempotency_records_user_key（user_id + idempotency_key）上撞唯一
        # 约束。若把这个冲突留给调用方的 commit 去抛，就是一个 500；这里提前
        # flush，把竞态翻译成 409 + 赢家 id。
        with db.begin_nested():
            db.flush()
    except IntegrityError:
        # 撞约束后 session 的这次 flush 已失败，SQLAlchemy 要求先回滚才能再查询。
        # 回滚整笔事务正是我们想要的：输家刚创建的资源必须随之丢弃，不能留下
        # 「库里有两个资源、映射只认一个」的状态。调用方都是把本函数放在 commit
        # 前的最后一步，回滚不会牵连其他已提交的写入。
        db.rollback()
        winner_resource_id = find_created_resource_id(db, user, resource_type, idempotency_key)
        raise IdempotencyConflict(resource_type, idempotency_key, winner_resource_id) from None
    # Committed by the caller together with the resource itself.
