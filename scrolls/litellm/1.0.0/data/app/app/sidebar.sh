#!/bin/sh
set -eu
umask 077
export GATEWAY="${DRUID_PORT_GATEWAY_INTERNAL_HOST:?}:${DRUID_PORT_GATEWAY:?}"
SIDEBAR_KEY=$(cat /credentials/SIDEBAR_KEY)
export SIDEBAR_KEY
# Wait for the database-backed proxy, then register the scoped key once.
curl -fsS --noproxy '*' --retry 90 --retry-all-errors --retry-delay 2 --max-time 5 \
  "http://$GATEWAY/health/readiness" -o /dev/null
models() {
  curl -sS --max-time 10 -w "%{http_code}" --noproxy '*' -H "Authorization: Bearer $SIDEBAR_KEY" "http://$GATEWAY/v1/models" -o /dev/null
}
status=$(models)
if [ "$status" = 401 ] || [ "$status" = 403 ]; then
  curl -fsS --noproxy '*' -H "Authorization: Bearer $(cat /credentials/LITELLM_MASTER_KEY)" \
    --json "{\"key\":\"$SIDEBAR_KEY\",\"models\":[\"all-proxy-models\"],\"allowed_routes\":[\"/v1/models\",\"/v1/chat/completions\",\"/v1/responses\"]}" \
    "http://$GATEWAY/key/generate" -o /dev/null
  status=$(models)
fi
[ "$status" = 200 ] || { echo "LiteLLM model discovery failed (HTTP $status)" >&2; exit 1; }
envsubst '$GATEWAY $SIDEBAR_KEY' </scroll/nginx.conf >/tmp/nginx.conf
exec nginx -c /tmp/nginx.conf -g 'daemon off;'
