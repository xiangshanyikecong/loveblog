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

"""add user timezone preferences and cottage meetups

- ``users.timezone`` + quiet-hours window: partner-local clock and push
  suppression during the recipient's night.
- ``cottage_meetups``: planned in-person meetings with itinerary segments and
  linked wishlist ids (见面倒计时 + 行程协作).

Revision ID: 20261213_1000
Revises: 20260927_1200
Create Date: 2026-12-13
"""

from alembic import op
import sqlalchemy as sa

revision = "20261213_1000"
down_revision = "20260927_1200"
branch_labels = None
depends_on = None


def upgrade() -> None:
    bind = op.get_bind()
    insp = sa.inspect(bind)

    user_columns = {column["name"] for column in insp.get_columns("users")}
    if "timezone" not in user_columns:
        op.add_column("users", sa.Column("timezone", sa.String(length=64), nullable=True))
    if "quiet_hours_start" not in user_columns:
        op.add_column("users", sa.Column("quiet_hours_start", sa.String(length=5), nullable=True))
    if "quiet_hours_end" not in user_columns:
        op.add_column("users", sa.Column("quiet_hours_end", sa.String(length=5), nullable=True))

    existing_tables = set(insp.get_table_names())
    if "cottage_meetups" not in existing_tables:
        op.create_table(
            "cottage_meetups",
            sa.Column("id", sa.Integer(), nullable=False),
            sa.Column("rid", sa.String(length=36), nullable=False),
            sa.Column("creator_id", sa.Integer(), nullable=False),
            sa.Column("title", sa.String(length=160), nullable=False),
            sa.Column("location", sa.String(length=200), nullable=True),
            sa.Column("meet_at", sa.DateTime(timezone=True), nullable=False),
            sa.Column("end_at", sa.DateTime(timezone=True), nullable=True),
            sa.Column("note", sa.Text(), nullable=True),
            sa.Column("segments", sa.JSON(), nullable=False),
            sa.Column("linked_wish_ids", sa.JSON(), nullable=False),
            sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
            sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
            sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True),
            sa.Column("version", sa.Integer(), nullable=False),
            sa.Column("client_idempotency_key", sa.String(length=128), nullable=True),
            sa.ForeignKeyConstraint(["creator_id"], ["users.id"]),
            sa.PrimaryKeyConstraint("id"),
            sa.UniqueConstraint(
                "creator_id", "client_idempotency_key", name="uq_cottage_meetup_creator_idempotency"
            ),
        )
        op.create_index("ix_cottage_meetups_rid", "cottage_meetups", ["rid"], unique=True)
        op.create_index("ix_cottage_meetups_creator_id", "cottage_meetups", ["creator_id"])
        op.create_index("ix_cottage_meetups_meet_at", "cottage_meetups", ["meet_at"])
        op.create_index("ix_cottage_meetups_deleted_at", "cottage_meetups", ["deleted_at"])


def downgrade() -> None:
    bind = op.get_bind()
    insp = sa.inspect(bind)

    existing_tables = set(insp.get_table_names())
    if "cottage_meetups" in existing_tables:
        op.drop_table("cottage_meetups")

    user_columns = {column["name"] for column in insp.get_columns("users")}
    if "quiet_hours_end" in user_columns:
        op.drop_column("users", "quiet_hours_end")
    if "quiet_hours_start" in user_columns:
        op.drop_column("users", "quiet_hours_start")
    if "timezone" in user_columns:
        op.drop_column("users", "timezone")
