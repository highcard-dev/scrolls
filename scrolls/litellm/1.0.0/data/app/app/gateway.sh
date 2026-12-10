#!/bin/sh
set -eu

export DATABASE_HOST="${DRUID_PORT_POSTGRES_INTERNAL_HOST:?missing PostgreSQL service host}"
export DATABASE_PORT="${DRUID_PORT_POSTGRES:?missing PostgreSQL service port}"
export DATABASE_USER=litellm DATABASE_NAME=litellm
export DATABASE_PASSWORD="${POSTGRES_PASSWORD:?missing PostgreSQL password}"
exec /app/docker-entrypoint.sh proxy --host 0.0.0.0 --port 4000 --config /scroll/config.yaml
