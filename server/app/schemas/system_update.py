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

"""Request/response schemas for update checking and one-click upgrade."""

from pydantic import BaseModel, ConfigDict, Field, field_validator


class UpdateReleaseAsset(BaseModel):
    """One downloadable attached to the upstream GitHub release."""

    name: str
    size: int = 0


class UpdateRelease(BaseModel):
    """The newest acceptable upstream release, as cached from GitHub."""

    version: str
    prerelease: bool = False
    name: str
    published_at: str | None = None
    html_url: str = ""
    notes: str = ""
    assets: list[UpdateReleaseAsset] = Field(default_factory=list)


class UpdateTask(BaseModel):
    """Progress of the current/last upgrade, merged from the updater sidecar."""

    task_id: str
    action: str
    target_version: str | None = None
    state: str
    started_at: float | None = None
    updated_at: str | None = None
    exit_code: int | None = None
    message: str | None = None
    log_tail: list[str] = Field(default_factory=list)
    started_by: str | None = None


class UpdateStateResponse(BaseModel):
    """Everything the admin panel needs to render the update section."""

    current_version: str
    version_source: str
    check_enabled: bool
    include_prereleases: bool
    # Which second factor this account must present to authorize an upgrade:
    # ``totp`` when 2FA is on, otherwise the account password.
    second_factor: str
    updater_available: bool
    updater_reason: str | None = None
    latest: UpdateRelease | None = None
    update_available: bool
    check_status: str
    check_error: str | None = None
    last_checked_at: str | None = None
    next_check_after_seconds: int = 0
    task: UpdateTask | None = None


class UpdateCheckRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    force: bool = True


class UpdateApplyRequest(BaseModel):
    """Upgrade request, gated by a second factor in the route handler.

    ``target_version`` is advisory: the handler only accepts the version it
    already fetched from GitHub, so an arbitrary string never reaches the
    updater's argv.
    """

    model_config = ConfigDict(extra="forbid")

    action: str = Field(default="apply", pattern="^(apply|redeploy)$")
    target_version: str = Field(default="", max_length=40)
    password: str | None = Field(default=None, max_length=128)
    totp: str | None = Field(default=None, max_length=16)

    @field_validator("totp", "password")
    @classmethod
    def _strip_codes(cls, value: str | None) -> str | None:
        return value.strip() if isinstance(value, str) else value


class UpdateApplyResponse(BaseModel):
    """Acknowledgement that the sidecar took the job — not that it finished."""

    task_id: str
    state: str
