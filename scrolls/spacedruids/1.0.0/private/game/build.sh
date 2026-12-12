#!/bin/sh
set -eu
cd -- "$(dirname -- "$0")"
exec sh ./compile.sh Cargo.toml ../../dist --document=src/view.openui "$@"
