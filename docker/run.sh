#!/bin/sh
# Build/run helper. Uses plain `docker run --network host` on purpose: no docker network
# (compose default network / user-defined bridge) is created, so the VM's own network and
# routes (e.g. the Cloud SQL private IP) are left untouched.
#
#   DEV  (build VM):  docker/run.sh build | save          -> dist/e-tutor-mage-search_<TAG>.tar.gz
#   (transfer):       scp dist/*.tar.gz* user@prod:<dir>
#   PROD (VM):        docker/run.sh load <file> | restore | up | down | logs
#
# Images:  e-tutor-mage-search:$TAG  (service)   etutor-mage-db-restore:$TAG  (pg_restore job)
#   TAG       image tag (default: latest)
#   ENV_FILE  env file injected into containers (default: api/.env)
#   PORT      service port (default: 8061)
set -eu
cd "$(dirname "$0")/.."

ENV_FILE="${ENV_FILE:-api/.env}"
TAG="${TAG:-latest}"
API_IMG="e-tutor-mage-search:$TAG"
RESTORE_IMG="etutor-mage-db-restore:$TAG"
NAME=e-Tutor-mage-search

case "${1:-}" in
  build)
    docker build -t "$API_IMG" api
    docker build -f docker/restore/Dockerfile -t "$RESTORE_IMG" .
    ;;
  save)
    mkdir -p dist
    out="dist/e-tutor-mage-search_${TAG}.tar.gz"
    docker save "$API_IMG" "$RESTORE_IMG" | gzip > "$out"
    (cd dist && sha256sum "$(basename "$out")" > "$(basename "$out").sha256")
    ls -lh "$out" "$out.sha256"
    ;;
  load)
    f="${2:?usage: $0 load <file.tar.gz>}"
    if [ -f "$f.sha256" ]; then
      (cd "$(dirname "$f")" && sha256sum -c "$(basename "$f").sha256")
    fi
    docker load -i "$f"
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
    echo "usage: $0 {build|save|load <file>|restore|up|down|logs}" >&2
    exit 2
    ;;
esac
