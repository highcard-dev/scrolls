#!/bin/sh
set -eu
# A private volume survives restarts. Never rotate existing database/encryption keys.
umask 077
for name in POSTGRES_PASSWORD LITELLM_MASTER_KEY LITELLM_SALT_KEY SIDEBAR_KEY; do
  file="/credentials/$name"
  if [ ! -s "$file" ]; then
    value=$(printenv "$name" || true)
    if [ -z "$value" ]; then
      value=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')
      [ "${#value}" = 64 ]
      if [ "$name" != POSTGRES_PASSWORD ]; then value="sk-$value"; fi
    fi
    printf %s "$value" >"$file.tmp"
    mv "$file.tmp" "$file"
  fi
  chown 65532:65532 "$file"
  chmod 0400 "$file"
done
