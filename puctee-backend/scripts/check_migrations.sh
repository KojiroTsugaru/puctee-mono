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
git diff --exit-code --no-renames --diff-filter=DMRT origin/main -- alembic/versions
mkdir -p "$work/main"
git -C .. archive origin/main:puctee-backend/alembic versions | tar -x -C "$work/main"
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
for db in clean upgrade; do
    createdb "$db"
    psql -X -d "$db" -v ON_ERROR_STOP=1 -c "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated;"
    export DATABASE_URL="postgresql:///$db?host=$work"
    if [[ "$db" == upgrade ]]; then
        python -m alembic upgrade "$baseline"
    fi
    python -m alembic upgrade head
    [[ "$(psql -XAt -d "$db" -c 'SELECT version_num FROM alembic_version')" == "$target" ]]
done

export ARRIVAL_TEST_DB="postgresql+asyncpg:///upgrade?host=$work"
export MIGRATED_TEST_DB="$ARRIVAL_TEST_DB"
python -m pytest tests -q
