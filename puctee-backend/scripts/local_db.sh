#!/usr/bin/env bash
# Dedicated development cluster, separate from the system PostgreSQL service.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$(pg_config --bindir):$PATH"
data="${XDG_DATA_HOME:-$HOME/.local/share}/puctee/postgres"
port=55432
umask 077

case "${1:-start}" in
    stop) exec pg_ctl -D "$data" -w stop ;;
    status) exec pg_ctl -D "$data" status ;;
    start) ;;
    *) echo "Usage: $0 [start|stop|status]" >&2; exit 2 ;;
esac

if [[ ! -f "$data/PG_VERSION" ]]; then
    if [[ -e .env.local ]]; then
        echo "Existing .env.local found. Refusing to overwrite local settings." >&2
        exit 1
    fi
    password=$(openssl rand -hex 24)
    initdb -D "$data" -U postgres --auth=scram-sha-256 --pwfile=<(echo "$password") \
        --no-locale -E UTF8
    cat > .env.local <<ENV
DATABASE_URL=postgresql://postgres:$password@localhost:$port/puctee
ENVIRONMENT=development
APNS_AUTH_KEY=
SUPABASE_SECRET_KEY=
SUPABASE_SERVICE_ROLE_KEY=
ENV
fi
if ! grep -q "^DATABASE_URL=postgresql://postgres:.*@localhost:$port/puctee$" .env.local || [[ -n "${DATABASE_URL:-}" ]]; then
    echo "Check .env.local and unset any exported DATABASE_URL before starting." >&2
    exit 1
fi
if ! pg_ctl -D "$data" status >/dev/null; then
    pg_ctl -D "$data" -l "$data/server.log" -o "-p $port -h localhost -k ''" -w start
fi
unset PGHOSTADDR PGSERVICE PGOPTIONS
PGPASSWORD=$(sed -n 's|^DATABASE_URL=postgresql://postgres:\([a-f0-9]*\)@localhost:.*|\1|p' .env.local)
export PGPASSWORD PGUSER=postgres PGHOST=localhost PGPORT="$port"
exists=$(psql -XAt -d postgres -c "SELECT 1 FROM pg_database WHERE datname='puctee'")
if [[ "$exists" != 1 ]]; then
    createdb puctee
fi
echo "Local database ready on localhost:$port. Run python -m alembic upgrade head."
