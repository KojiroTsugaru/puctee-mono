"""Server-only live locations. Never publish coordinates or membership changes."""
from alembic import op

revision = "57ac810bf9bd"
down_revision = "68b3fbd653a5"


def upgrade():
    op.execute("""
        CREATE TABLE public.location_shares (
            plan_id integer NOT NULL,
            user_id integer NOT NULL,
            PRIMARY KEY (plan_id, user_id),
            FOREIGN KEY (plan_id, user_id)
                REFERENCES public.plan_participants(plan_id, user_id) ON DELETE CASCADE,
            latitude double precision NOT NULL CHECK (latitude BETWEEN -90 AND 90),
            longitude double precision NOT NULL CHECK (longitude BETWEEN -180 AND 180),
            sampled_at timestamptz NOT NULL,
            plan_start timestamptz NOT NULL,
            updated_at timestamptz NOT NULL DEFAULT statement_timestamp(),
            expires_at timestamptz NOT NULL CHECK (
                expires_at > updated_at AND expires_at <= plan_start
                AND expires_at <= updated_at + interval '45 seconds'
            )
        )
    """)
    op.execute("CREATE INDEX ix_share_expiry ON public.location_shares (expires_at)")
    op.execute("""
        CREATE TABLE public.revoked_live_sessions (
            sid text PRIMARY KEY,
            expires_at timestamptz NOT NULL DEFAULT (now() + interval '31 days')
        )
    """)
    # Direct Data API writes to membership or identity would bypass relay checks.
    # FastAPI connects as the database owner. Neither client role needs access.
    for name in ("location_shares", "revoked_live_sessions", "plans", "users", "plan_participants", "plan_invites",
                 "alembic_version"):
        op.execute(f"ALTER TABLE public.{name} ENABLE ROW LEVEL SECURITY")
        op.execute(f"REVOKE ALL ON public.{name} FROM PUBLIC")
        op.execute(f"""
            DO $$ BEGIN
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'anon') THEN
                    REVOKE ALL ON public.{name} FROM anon;
                END IF;
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'authenticated') THEN
                    REVOKE ALL ON public.{name} FROM authenticated;
                END IF;
            END $$
        """)


def downgrade():
    # Do not restore insecure client grants on existing tables.
    op.drop_table("revoked_live_sessions", schema="public")
    op.drop_table("location_shares", schema="public")
