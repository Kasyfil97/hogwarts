#!/bin/sh
# pg_restore the baked-in dump into the Postgres given by PG_* env vars, then exit.
#   RESTORE_FAIL_ON_ERROR=true  exit non-zero if pg_restore reports any error (default: false)
#   DUMP_PATH                   override dump location (default /data/public_schema.dump)
set -u

DUMP="${DUMP_PATH:-/data/public_schema.dump}"
: "${PG_HOST:?PG_HOST is required}"
: "${PG_DBNAME:?PG_DBNAME is required}"
: "${PG_USER:?PG_USER is required}"

export PGPASSWORD="${PG_PASSWORD:-}"
[ -n "${PG_SSLMODE:-}" ] && export PGSSLMODE="$PG_SSLMODE"

echo "[restore] pg_restore -> ${PG_HOST}:${PG_PORT:-5432}/${PG_DBNAME}"
pg_restore --host "$PG_HOST" --port "${PG_PORT:-5432}" --username "$PG_USER" \
    --dbname "$PG_DBNAME" --clean --if-exists --no-owner --no-privileges \
    --verbose "$DUMP" 2>/tmp/restore.err
rc=$?

if [ "$rc" -ne 0 ]; then
    echo "[restore] pg_restore exit=$rc (last lines):"
    tail -n 15 /tmp/restore.err
    case "${RESTORE_FAIL_ON_ERROR:-false}" in
        true|TRUE|1|yes) exit "$rc" ;;
        *) echo "[restore] continuing (RESTORE_FAIL_ON_ERROR=false)" ;;
    esac
else
    echo "[restore] done"
fi
