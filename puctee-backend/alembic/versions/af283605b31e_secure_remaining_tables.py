"""Restrict direct Supabase access to the remaining backend tables."""
from alembic import op

revision = "af283605b31e"
down_revision = "d13f0a8c6b29"


def upgrade():
    for table in (
        "blocked_users",
        "content_reports",
        "friend_invites",
        "locations",
        "notifications",
        "penalties",
        "penalty_approval_requests",
        "user_friends",
        "user_trust_stats",
    ):
        op.execute(f"ALTER TABLE public.{table} ENABLE ROW LEVEL SECURITY")
        op.execute(f"REVOKE ALL ON public.{table} FROM PUBLIC, anon, authenticated")


def downgrade():
    # Older backend versions also use the owner connection. Keep client access closed.
    pass
