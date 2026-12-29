#!/usr/bin/env bash
# Run from the backend virtual environment. Never connect to the configured app DB.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$(pg_config --bindir):$PATH"
work=$(mktemp -d /tmp/puctee-ci.XXXXXXXX)
cleanup() {
    if [[ -f "$work/data/postmaster.pid" ]]; then
        pg_ctl -D "$work/data" -m fast -w stop
    fi
    rm -rf "$work"
}
trap cleanup EXIT

# main is the production migration baseline. Never rewrite its migration history.
base_ref=${MIGRATION_BASE_REF:-origin/main}
git diff --exit-code --no-renames --diff-filter=DMRT "$base_ref" -- alembic/versions
mkdir -p "$work/main"
git -C .. archive "$base_ref:puctee-backend/alembic" versions | tar -x -C "$work/main"
head_revision() {
    python - "$1" <<'PY'
import sys
from alembic.script import ScriptDirectory

heads = ScriptDirectory(sys.argv[1]).get_heads()
if len(heads) != 1:
    sys.exit(f"Expected one Alembic head in {sys.argv[1]}, found {heads}")
print(heads[0])
PY
}
baseline=$(head_revision "$work/main")
target=$(head_revision alembic)
echo "Testing clean install and upgrade from main ($baseline) to $target"

# Only the owner can reach this cluster through its private socket directory.
unset PGSERVICE PGHOSTADDR PGOPTIONS PGDATABASE PGPORT PGUSER
export PGHOST="$work"
initdb -D "$work/data" --auth=trust --no-locale -E UTF8 >/dev/null
pg_ctl -D "$work/data" -l "$work/log" -o "-k $work -h ''" -w start
export SECRET_KEY=ci-only APNS_AUTH_KEY_ID=test APNS_TEAM_ID=test
export APNS_BUNDLE_ID=test APNS_USE_SANDBOX=true APNS_AUTH_KEY=""
export SUPABASE_URL="" SUPABASE_SECRET_KEY="" SUPABASE_SERVICE_ROLE_KEY=""
psql -X -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE anon; CREATE ROLE authenticated;"
for db in clean upgrade legacy; do
    createdb "$db"
    psql -X -d "$db" -v ON_ERROR_STOP=1 -c "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated;"
    export DATABASE_URL="postgresql:///$db?host=$work"
    if [[ "$db" == upgrade ]]; then
        python -m alembic upgrade "$baseline"
    elif [[ "$db" == legacy ]]; then
        # J09 uses real pre-sharing rows, including an ambiguous creator.
        python -m alembic upgrade 9bc7150ae421
        psql -X -d "$db" -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO users(id, username, display_name, email, hashed_password, is_active)
SELECT i, 'legacy' || i, 'Fixture', 'legacy' || i || '@example.com', 'fixture', true
FROM generate_series(1,3) AS i;
INSERT INTO plans(id, title, status, start_time)
SELECT i, 'Fixture', 'upcoming', now() + interval '1 day' FROM generate_series(1,2) AS i;
INSERT INTO plan_participants(plan_id,user_id) VALUES (1,1),(1,2),(2,1),(2,2);
INSERT INTO plan_invites(plan_id,user_id,status) VALUES (1,1,'accepted'),(1,3,'pending');
SQL
    fi
    python -m alembic upgrade head
    [[ "$(psql -XAt -d "$db" -c 'SELECT version_num FROM alembic_version')" == "$target" ]]
done

psql -X -d legacy -v ON_ERROR_STOP=1 <<'SQL'
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM plans WHERE id=1 AND host_id=2 AND friends_only
                   AND share_code IS NULL AND share_token IS NULL)
       OR NOT EXISTS (SELECT FROM plans WHERE id=2 AND host_id IS NULL)
       OR (SELECT array_agg(user_id ORDER BY user_id) FROM plan_participants WHERE plan_id=1)
          IS DISTINCT FROM ARRAY[1,2] THEN
        RAISE EXCEPTION 'Legacy plan ownership or roster changed unexpectedly';
    END IF;
END $$;
SQL

export ARRIVAL_TEST_DB="postgresql+asyncpg:///upgrade?host=$work"
export MIGRATED_TEST_DB="$ARRIVAL_TEST_DB"
python -m pytest tests -q
