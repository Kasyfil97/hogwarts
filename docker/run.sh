#!/bin/sh
# Build/run helper. Uses plain `docker run --network host` on purpose: no docker network
# (compose default network / user-defined bridge) is created, so the VM's own network and
# routes (e.g. the Cloud SQL private IP) are left untouched.
#
#   docker/run.sh build     build both images
#   docker/run.sh restore   one-shot pg_restore into the Postgres from api/.env
#   docker/run.sh up        start the API (detached, port $PORT from env, default 8061)
#   docker/run.sh down      stop + remove the API container
#   docker/run.sh logs      follow API logs
set -eu
cd "$(dirname "$0")/.."

ENV_FILE="${ENV_FILE:-api/.env}"
API_IMG=e-tutor-mage-search
RESTORE_IMG=planner-db-restore
NAME=e-Tutor-mage-search

case "${1:-}" in
  build)
    docker build -t "$API_IMG" api
    docker build -f docker/restore/Dockerfile -t "$RESTORE_IMG" .
    ;;
  restore)
    docker run --rm --network host --env-file "$ENV_FILE" "$RESTORE_IMG"
    ;;
  up)
    docker run -d --name "$NAME" --restart unless-stopped --network host \
        --env-file "$ENV_FILE" -e PORT="${PORT:-8061}" "$API_IMG"
    ;;
  down)
    docker rm -f "$NAME"
    ;;
  logs)
    docker logs -f "$NAME"
    ;;
  *)
    echo "usage: $0 {build|restore|up|down|logs}" >&2
    exit 2
    ;;
esac
