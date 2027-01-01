"""Track active plan countdowns and prevent duplicate starts."""
from alembic import op
import sqlalchemy as sa

revision = "c26b61ac1001"
down_revision = "ba4516df4820"


def upgrade():
    op.create_table(
        "plan_activities",
        sa.Column("occurrence", sa.String(), primary_key=True),
        sa.Column("owner", sa.Integer(), nullable=False),
        sa.Column("installation", sa.String(), nullable=False),
        sa.Column("plan_id", sa.Integer(), nullable=False),
        sa.Column("start_time", sa.DateTime(timezone=True), nullable=False),
        sa.Column("active_owner", sa.Integer(), unique=True),
        sa.Column("token", sa.String()),
        sa.Column("state", sa.JSON(none_as_null=True)),
        sa.Column("next_check", sa.DateTime(timezone=True)),
        sa.UniqueConstraint("owner", "installation", "plan_id", "start_time",
                            name="uq_activity_occurrence"),
    )
    op.execute("ALTER TABLE plan_activities ENABLE ROW LEVEL SECURITY")
    op.execute("REVOKE ALL ON plan_activities FROM PUBLIC, anon, authenticated")
    op.create_index("ix_plan_activities_next_check", "plan_activities", ["next_check"])
    op.create_index("ix_plans_activity_start", "plans", ["start_time"])


def downgrade():
    op.drop_index("ix_plans_activity_start", table_name="plans")
    op.drop_table("plan_activities")
