"""Bind verified subjects to existing Puctee accounts. Passwords are already nullable."""
from alembic import op
import sqlalchemy as sa

revision = "c42717dc5f11"
down_revision = "b271dc0817ca"


def upgrade():
    op.create_table(
        "provider_identities",
        sa.Column("provider", sa.String, primary_key=True),
        sa.Column("subject", sa.String, primary_key=True),
        sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id", ondelete="CASCADE"),
                  unique=True, nullable=False),
        sa.Column("encrypted_refresh", sa.String),
    )
    op.create_table(
        "provider_attempts",
        sa.Column("digest", sa.String, primary_key=True),
        sa.Column("provider", sa.String, nullable=False),
        sa.Column("client", sa.String, nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), index=True, nullable=False),
        sa.Column("subject", sa.String),
        sa.Column("email", sa.String),
        sa.Column("encrypted_refresh", sa.String),
    )
    for table in ("provider_identities", "provider_attempts"):
        op.execute(f"ALTER TABLE {table} ENABLE ROW LEVEL SECURITY")
        op.execute(f"REVOKE ALL ON {table} FROM PUBLIC, anon, authenticated")


def downgrade():
    op.drop_table("provider_attempts")
    op.drop_table("provider_identities")
