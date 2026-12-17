#!/bin/sh
set -eu
export DATABASE_HOST="${DRUID_PORT_POSTGRES_INTERNAL_HOST:?missing PostgreSQL service host}"
export DATABASE_PORT="${DRUID_PORT_POSTGRES:?missing PostgreSQL service port}"
export DATABASE_USER=litellm DATABASE_NAME=litellm
export DATABASE_PASSWORD="$(cat /credentials/POSTGRES_PASSWORD)"
export LITELLM_MASTER_KEY="$(cat /credentials/LITELLM_MASTER_KEY)"
export LITELLM_SALT_KEY="$(cat /credentials/LITELLM_SALT_KEY)"
exec /app/docker-entrypoint.sh proxy --host 0.0.0.0 --port 4000 --config /scroll/config.yaml
