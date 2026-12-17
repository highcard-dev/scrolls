#!/bin/sh
set -eu
umask 077
# Keep provider secrets in the container, outside the persistent OAuth volume.
cat /data/app/config.yaml >/tmp/gateway.yaml
if [ -n "${PROVIDER_KEYS:-}" ]; then
  printf "\napi-keys:\n" >>/tmp/gateway.yaml
  printf "%s\n" "$PROVIDER_KEYS" | sed "s/^/  /" >>/tmp/gateway.yaml
fi
unset PROVIDER_KEYS
exec /CLIProxyAPI/CLIProxyAPI --config /tmp/gateway.yaml --local-model
