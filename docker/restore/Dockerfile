# One-shot job: pg_restore public_schema.dump into the Postgres named by PG_* env vars, then exit.
# Build (context = repo root):  docker build -f docker/restore/Dockerfile -t etutor-mage-db-restore .
# Run:  docker run --rm --network host --env-file api/.env etutor-mage-db-restore
# The dump is archive 1.16 (pg_dump 17) -> client must be >= 17. No secrets are baked in.
FROM alpine:3.22

RUN apk add --no-cache postgresql17-client \
    && adduser -D -u 10001 restore

COPY --chown=restore:restore public_schema.dump /data/public_schema.dump
COPY --chown=restore:restore docker/restore/restore.sh /usr/local/bin/restore.sh

USER restore
ENTRYPOINT ["sh", "/usr/local/bin/restore.sh"]
