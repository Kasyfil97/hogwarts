#!/usr/bin/env bash
# Cek dari VM: bisa menjangkau Postgres dan embedding service sesuai api/.env.
# (Azure/AWS tidak dicek.)  Pemakaian:  docker/check_connectivity.sh [path/.env]
# Exit 0 = semua OK, 1 = ada yang gagal.
set -u
cd "$(dirname "$0")/.."
ENV_FILE="${1:-${ENV_FILE:-api/.env}}"
[ -f "$ENV_FILE" ] || { echo "env file tidak ditemukan: $ENV_FILE"; exit 1; }

# baca KEY=VALUE apa adanya (format docker --env-file), tanpa meng-eval isi file
getv() { grep -E "^$1=" "$ENV_FILE" | tail -n1 | cut -d= -f2-; }

PG_HOST=$(getv PG_HOST);       PG_PORT=$(getv PG_PORT);     PG_PORT=${PG_PORT:-5432}
PG_DBNAME=$(getv PG_DBNAME);   PG_USER=$(getv PG_USER);     PG_PASSWORD=$(getv PG_PASSWORD)
PG_SSLMODE=$(getv PG_SSLMODE)
EMBED_URL=$(getv EMBED_URL);   EMBED_TOKEN=$(getv EMBED_TOKEN)
EMBED_MODEL=$(getv EMBED_MODEL); EMBED_MODEL=${EMBED_MODEL:-BAAI/bge-m3}

RESTORE_IMG="etutor-mage-db-restore:${TAG:-latest}"   # sama dengan docker/run.sh

fail=0
ok()   { echo "  [OK]   $*"; }
bad()  { echo "  [FAIL] $*"; fail=1; }
skip() { echo "  [SKIP] $*"; }

echo "== Postgres  (${PG_HOST:-<kosong>}:${PG_PORT})"
if [ -z "$PG_HOST" ] || [ -z "$PG_USER" ] || [ -z "$PG_DBNAME" ]; then
  bad "PG_HOST / PG_USER / PG_DBNAME belum diisi di $ENV_FILE"
else
  if timeout 5 bash -c "exec 3<>/dev/tcp/$PG_HOST/$PG_PORT" 2>/dev/null; then
    ok "TCP $PG_HOST:$PG_PORT terjangkau"
    export PGPASSWORD="$PG_PASSWORD" PGCONNECT_TIMEOUT=8
    [ -n "$PG_SSLMODE" ] && export PGSSLMODE="$PG_SSLMODE"
    q="SELECT 1"
    if command -v psql >/dev/null 2>&1; then
      runner=(psql)
    elif docker image inspect "$RESTORE_IMG" >/dev/null 2>&1; then
      runner=(docker run --rm --network host -e PGPASSWORD -e PGCONNECT_TIMEOUT
              -e PGSSLMODE --entrypoint psql "$RESTORE_IMG")
    else
      runner=()
    fi
    if [ ${#runner[@]} -gt 0 ]; then
      if out=$("${runner[@]}" -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DBNAME" \
                 -tAc "$q" 2>&1) && [ "$out" = "1" ]; then
        ok "login + query berhasil (user=$PG_USER db=$PG_DBNAME)"
      else
        bad "login/query gagal: $(echo "$out" | head -n1)"
      fi
    else
      skip "psql / image etutor-mage-db-restore tidak ada -> hanya cek TCP (login tidak diuji)"
    fi
  else
    bad "TCP $PG_HOST:$PG_PORT tidak terjangkau (cek VPC/firewall/IP)"
  fi
fi

echo "== Embedding (${EMBED_URL:-<kosong>})"
if [ -z "$EMBED_URL" ]; then
  bad "EMBED_URL belum diisi di $ENV_FILE"
elif ! command -v curl >/dev/null 2>&1; then
  bad "curl tidak terpasang di VM"
else
  tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
  code=$(curl -sS -m 15 -o "$tmp" -w '%{http_code}' -X POST "$EMBED_URL" \
          -H "Authorization: Bearer $EMBED_TOKEN" -H "Content-Type: application/json" \
          -d "{\"model\":\"$EMBED_MODEL\",\"input\":[\"ping\"]}" 2>"$tmp.err") || code=000
  if [ "$code" = "200" ] && grep -q '"embedding"' "$tmp"; then
    ok "HTTP 200 + vektor embedding diterima"
  elif [ "$code" = "000" ]; then
    bad "tidak terjangkau: $(head -n1 "$tmp.err")"
  else
    bad "HTTP $code (cek EMBED_URL / EMBED_TOKEN / EMBED_MODEL)"
  fi
  rm -f "$tmp.err"
fi

echo
[ "$fail" -eq 0 ] && echo "Semua cek lolos." || echo "Ada cek yang gagal."
exit "$fail"
