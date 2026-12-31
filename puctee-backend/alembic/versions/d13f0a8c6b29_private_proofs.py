"""Keep private proof references and a durable deletion outbox."""
from alembic import op
import sqlalchemy as sa

revision = "d13f0a8c6b29"
down_revision = "c42717dc5f11"


def upgrade():
    table = "penalty_approval_requests"
    op.add_column(table, sa.Column("proof_key", sa.String, unique=True))
    op.add_column(table, sa.Column("proof_expires_at", sa.DateTime(timezone=True)))
    op.create_index("ix_penalty_approval_requests_proof_expires_at", table, ["proof_expires_at"])
    op.create_table(
        "proof_deletions",
        sa.Column("key", sa.String, primary_key=True),
        sa.Column("due_at", sa.DateTime(timezone=True), nullable=False, index=True),
        sa.Column("attempts", sa.Integer, nullable=False),
    )
    op.execute("ALTER TABLE proof_deletions ENABLE ROW LEVEL SECURITY")
    op.execute("REVOKE ALL ON proof_deletions FROM PUBLIC, anon, authenticated")


def downgrade():
    # Never discard the only reference to a private object.
    if op.get_bind().scalar(sa.text(
        "SELECT EXISTS (SELECT FROM proof_deletions) OR EXISTS "
        "(SELECT FROM penalty_approval_requests WHERE proof_key IS NOT NULL)"
    )):
        raise RuntimeError("Drain or migrate private proofs before downgrading")
    op.drop_table("proof_deletions")
    op.drop_column("penalty_approval_requests", "proof_expires_at")
    op.drop_column("penalty_approval_requests", "proof_key")
