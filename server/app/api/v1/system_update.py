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

"""Admin endpoints: check for upstream releases and trigger an upgrade.

Authorization model (see docs/design/UPDATE_CHECK_AND_APPLY_DESIGN.md §5):

* No anonymous surface. Exact versions and deploy logs are a disclosure risk, so
  everything here needs a logged-in partner — unlike ``/health``, which stays
  version-free on purpose.
* The upgrade itself additionally requires a second factor, because it makes the
  server run a deployment. A hijacked cookie alone must not be enough.
* The version to deploy is taken from *our* cached GitHub answer, never from the
  request body: whatever a client sends as ``target_version`` is only compared
  against it, never passed through.
"""

from __future__ import annotations

import logging

from fastapi import APIRouter, Depends, HTTPException, Request, status
from sqlalchemy.orm import Session

from app.api.deps import ensure_partner, get_current_user
from app.api.v1.totp import _verify_second_factor
from app.core.rate_limit import limiter
from app.core.security import verify_password
from app.db.session import get_db
from app.models.user import User
from app.schemas.system_update import (
    UpdateApplyRequest,
    UpdateApplyResponse,
    UpdateCheckRequest,
    UpdateStateResponse,
)
from app.services import update_agent, update_check
from app.services.audit import write_audit_log

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/system/update", tags=["system"])


def _second_factor_kind(user: User) -> str:
    return "totp" if user.totp_enabled else "password"


def _require_second_factor(
    db: Session, user: User, *, password: str | None, totp: str | None
) -> None:
    """Re-authenticate before a privileged action (TOTP if enrolled, else password)."""
    if user.totp_enabled:
        if not totp:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail={"code": "second_factor_required", "message": "需要动态验证码"},
            )
        if not _verify_second_factor(db, user, totp):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail={"code": "second_factor_invalid", "message": "动态验证码无效"},
            )
        return

    if not password:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={"code": "second_factor_required", "message": "需要账号口令"},
        )
    if not verify_password(password, user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail={"code": "second_factor_invalid", "message": "口令不正确"},
        )


def _build_state(current_user: User) -> UpdateStateResponse:
    payload = update_check.build_status()
    updater_available, updater_reason = update_agent.probe()
    payload["updater_available"] = updater_available
    payload["updater_reason"] = updater_reason
    payload["second_factor"] = _second_factor_kind(current_user)
    payload["task"] = update_agent.resolve_task()
    return UpdateStateResponse(**payload)


@router.get("/state", response_model=UpdateStateResponse)
def read_update_state(
    current_user: User = Depends(get_current_user),
) -> UpdateStateResponse:
    """Current version, newest upstream release, and the running/last task."""
    ensure_partner(current_user)
    return _build_state(current_user)


@router.post("/check", response_model=UpdateStateResponse)
def check_for_updates(
    payload: UpdateCheckRequest,
    current_user: User = Depends(get_current_user),
) -> UpdateStateResponse:
    """Force an upstream lookup; 429 while inside the minimum interval."""
    ensure_partner(current_user)
    cached = update_check.refresh(force=payload.force)
    if cached.get("check_status") == update_check.STATUS_THROTTLED:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail={
                "code": "update_check_throttled",
                "message": "检查更新过于频繁，请稍后再试",
                "next_check_after_seconds": update_check.seconds_until_next_check(),
            },
        )
    return _build_state(current_user)


@router.post(
    "/apply",
    response_model=UpdateApplyResponse,
    status_code=status.HTTP_202_ACCEPTED,
)
@limiter.limit("2/minute")
def apply_update(
    request: Request,
    payload: UpdateApplyRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> UpdateApplyResponse:
    """Hand a whitelisted deploy action to the privileged updater sidecar.

    Returns as soon as the sidecar has forked the job — completing the upgrade
    restarts this very process, so the result is observed later via
    ``GET /state``.
    """
    ensure_partner(current_user)

    try:
        _require_second_factor(
            db, current_user, password=payload.password, totp=payload.totp
        )
    except HTTPException:
        # 二次验证没过也要留痕：这类请求正是" cookie 被盗但没有口令"的形态。
        write_audit_log(
            db,
            action="system.update.apply",
            actor=current_user,
            result="failure",
            resource_type="system",
            detail={"reason": "second_factor", "action": payload.action},
        )
        raise

    target_version = ""
    if payload.action == update_agent.ACTION_APPLY:
        latest = update_check.read_cache().get("latest")
        if not isinstance(latest, dict) or not latest.get("version"):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail={
                    "code": "no_release_info",
                    "message": "尚未获取到上游版本信息，请先检查更新",
                },
            )
        target_version = str(latest["version"])
        requested = (payload.target_version or "").strip().lstrip("vV")
        if requested and requested != target_version:
            # The panel is showing a stale release; refuse rather than deploy a
            # version the operator has not actually seen.
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail={
                    "code": "invalid_target",
                    "message": "目标版本与最新可用版本不一致，请重新检查更新",
                    "expected": target_version,
                },
            )
        if not update_check.is_safe_tag(target_version):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail={"code": "invalid_target", "message": "上游版本号不合法"},
            )

    task_id = update_agent.new_task_id()
    if not update_agent.acquire_lock(task_id):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail={"code": "update_in_progress", "message": "已有升级任务正在进行"},
        )

    try:
        record = update_agent.start_task(
            task_id=task_id,
            action=payload.action,
            target_version=target_version,
            started_by=current_user.nickname or current_user.username,
        )
    except update_agent.UpdaterError as exc:
        # Only drop *our* hold: another task may have taken the slot meanwhile.
        update_agent.release_lock(task_id)
        write_audit_log(
            db,
            action="system.update.apply",
            actor=current_user,
            result="failure",
            resource_type="system",
            detail={"action": payload.action, "target": target_version, "error": exc.code},
        )
        code = exc.code
        status_code = {
            "updater_not_configured": status.HTTP_409_CONFLICT,
            "update_in_progress": status.HTTP_409_CONFLICT,
            "updater_unreachable": status.HTTP_503_SERVICE_UNAVAILABLE,
        }.get(code, status.HTTP_400_BAD_REQUEST)
        raise HTTPException(
            status_code=status_code,
            detail={"code": code, "message": str(exc.message)[:300]},
        ) from exc

    write_audit_log(
        db,
        action="system.update.apply",
        actor=current_user,
        resource_type="system",
        resource_id=record["task_id"],
        resource_name=target_version or "redeploy",
        detail={
            "action": payload.action,
            "target": target_version,
            "task_id": record["task_id"],
        },
    )
    logger.info(
        "Upgrade requested by uid=%s action=%s target=%s task=%s",
        current_user.uid,
        payload.action,
        target_version or "-",
        record["task_id"],
    )

    return UpdateApplyResponse(task_id=record["task_id"], state=record["state"])
