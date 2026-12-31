"""Persist pending plan edits, device schedules and arrival delivery state."""
from alembic import op
import sqlalchemy as sa

revision = "ba4516df4820"
down_revision = "af283605b31e"


def upgrade():
    op.add_column("users", sa.Column("reminder_device", sa.JSON(none_as_null=True)))
    op.add_column("plan_participants", sa.Column("pending_edit", sa.String()))
    op.add_column("plan_participants", sa.Column("push_retry_at", sa.DateTime(timezone=True)))
    op.add_column("plan_participants", sa.Column("arrival_sent", sa.Boolean(), nullable=False, server_default="false"))
    op.create_index("ix_pending_plan_edits", "plan_participants", ["plan_id"],
                    postgresql_where=sa.text("pending_edit IS NOT NULL"))


def downgrade():
    op.drop_index("ix_pending_plan_edits", table_name="plan_participants")
    for column in ("arrival_sent", "push_retry_at", "pending_edit"):
        op.drop_column("plan_participants", column)
    op.drop_column("users", "reminder_device")
