"""Persist ownership and revocable shared credentials."""
from alembic import op
import sqlalchemy as sa

revision = "b271dc0817ca"
down_revision = "9bc7150ae421"


def upgrade():
    op.add_column("plans", sa.Column("host_id", sa.Integer, sa.ForeignKey("users.id", ondelete="SET NULL")))
    op.add_column("plans", sa.Column("request_id", sa.String))
    op.create_unique_constraint("uq_host_request", "plans", ["host_id", "request_id"])
    op.add_column("plans", sa.Column("friends_only", sa.Boolean, nullable=False, server_default=sa.true()))
    for name in ("share_code", "share_token"):
        op.add_column("plans", sa.Column(name, sa.String, unique=True))
    # Legacy creators had a participant row but no invitation. Never promote
    # an arbitrary guest when the original creator has deleted their account.
    op.execute("""
        UPDATE plans p SET host_id = (
            SELECT min(m.user_id) FROM plan_participants m
            WHERE m.plan_id = p.id AND NOT EXISTS (
                SELECT 1 FROM plan_invites i WHERE i.plan_id=p.id AND i.user_id=m.user_id
            ) HAVING count(*) = 1
        )
    """)
    op.create_table("plan_removals",
        sa.Column("plan_id", sa.Integer, sa.ForeignKey("plans.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True))
    op.execute("ALTER TABLE plan_removals ENABLE ROW LEVEL SECURITY")
    op.execute("REVOKE ALL ON plan_removals FROM PUBLIC, anon, authenticated")


def downgrade():
    op.drop_table("plan_removals")
    op.drop_constraint("uq_host_request", "plans", type_="unique")
    op.drop_column("plans", "request_id")
    for name in ("host_id", "friends_only", "share_code", "share_token"):
        op.drop_column("plans", name)
