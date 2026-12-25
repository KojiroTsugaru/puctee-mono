"""Persist replayable check-ins and exclude plans already started at rollout."""
from alembic import op
import sqlalchemy as sa

revision = "ae91fb0123cd"
down_revision = "68b3fbd653a5"


def upgrade():
    op.add_column("plans", sa.Column("arrival_enabled", sa.Boolean(), nullable=False,
                                    server_default=sa.false()))
    op.execute("UPDATE plans SET arrival_enabled = true WHERE start_time > CURRENT_TIMESTAMP")
    op.alter_column("plans", "arrival_enabled", server_default=sa.true())
    for name in ("distance", "prev_trust_level", "new_trust_level"):
        op.add_column("plan_participants", sa.Column(name, sa.Float()))
    op.create_index("ix_plans_status_start", "plans", ["status", "start_time"])


def downgrade():
    op.drop_index("ix_plans_status_start", table_name="plans")
    for name in ("distance", "prev_trust_level", "new_trust_level"):
        op.drop_column("plan_participants", name)
    op.drop_column("plans", "arrival_enabled")
