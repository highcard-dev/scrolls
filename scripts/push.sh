#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

# Keep the catalog below readable: every release/local artifact is an explicit
# `run druid push ...` line. These env vars only retarget that catalog.
DRUID_BIN="${DRUID_BIN:-druid}"
SCROLL_PUSH_DRY_RUN="${SCROLL_PUSH_DRY_RUN:-0}"
SCROLL_REGISTRY_HOST="${SCROLL_REGISTRY_HOST:-artifacts.druid.gg}"
SCROLL_REGISTRY_NAMESPACE="${SCROLL_REGISTRY_NAMESPACE:-druid-team}"
SCROLL_DEMO_REGISTRY_NAMESPACE="${SCROLL_DEMO_REGISTRY_NAMESPACE:-}"
SCROLL_REGISTRY_USER="${SCROLL_REGISTRY_USER:-}"
SCROLL_REGISTRY_PASSWORD="${SCROLL_REGISTRY_PASSWORD:-}"
DRUID_CLI_VERSION="${DRUID_CLI_VERSION:-v0.1.283}"
SCROLL_PUSH_CATEGORIES="${SCROLL_PUSH_CATEGORIES:-1}"
SCROLL_PUSH_ARTIFACTS="${SCROLL_PUSH_ARTIFACTS:-1}"
SCROLL_PUSH_JOBS="${SCROLL_PUSH_JOBS:-2}"
# Publication remains closed until the Wasm worker cutover is ready.
SCROLL_COLDSTARTER_STAGE="${SCROLL_COLDSTARTER_STAGE:-off}"
SCROLL_COLDSTARTER_REFERENCES="${SCROLL_COLDSTARTER_REFERENCES:-}"
case "$SCROLL_COLDSTARTER_STAGE" in
  off|all) ;;
  *) echo "Invalid SCROLL_COLDSTARTER_STAGE: $SCROLL_COLDSTARTER_STAGE" >&2; exit 2 ;;
esac
SCROLL_PUSH_UI="${SCROLL_PUSH_UI:-1}"
# Optional fixed substring of an artifact's source path, e.g. /minecraft/.
SCROLL_PUSH_SOURCE_FILTER="${SCROLL_PUSH_SOURCE_FILTER:-}"
if [[ ! "$SCROLL_PUSH_JOBS" =~ ^[1-9][0-9]*$ ]]; then
  echo "SCROLL_PUSH_JOBS must be a positive integer (got: $SCROLL_PUSH_JOBS)" >&2
  exit 2
fi

# Used by PR CI to publish the same catalog as preview tags, for example:
# SCROLL_REGISTRY_NAMESPACE=druid-team-experimental SCROLL_TAG_SUFFIX=-pr123.
SCROLL_TAG_SUFFIX="${SCROLL_TAG_SUFFIX:-}"

registry_host="${SCROLL_REGISTRY_HOST#http://}"
registry_host="${registry_host#https://}"
registry_host="${registry_host%%/*}"
registry_prefix="${registry_host}/${SCROLL_REGISTRY_NAMESPACE}"
runtime_namespace="${SCROLL_REGISTRY_RUNTIME_NAMESPACE:-${SCROLL_REGISTRY_NAMESPACE}}"
runtime_prefix="${registry_host}/${runtime_namespace}"
runtime_image="${DRUID_SCROLL_RUNTIME_IMAGE:-${runtime_prefix}/druid:${DRUID_CLI_VERSION}}"
steamcmd_image="${DRUID_SCROLL_STEAMCMD_IMAGE:-${runtime_image}-steamcmd}"

push_pids=()
push_phase_failed=0
staged_dirs=()

cleanup_staged_dirs() {
  local dir
  ((${#staged_dirs[@]} == 0)) && return
  for dir in "${staged_dirs[@]}"; do
    rm -rf -- "$dir"
  done
}
trap cleanup_staged_dirs EXIT

wait_for_oldest_push() {
  local pid="${push_pids[0]}"

  local result=0
  wait "$pid" || result=$?
  if ((result != 0 && push_phase_failed == 0)); then
    push_phase_failed=$result
  fi
  push_pids=("${push_pids[@]:1}")
}

wait_for_push_phase() {
  while ((${#push_pids[@]} > 0)); do
    wait_for_oldest_push
  done

  local failed="$push_phase_failed"
  push_phase_failed=0
  return "$failed"
}

login_if_configured() {
  if [[ "$SCROLL_PUSH_DRY_RUN" = "1" ]]; then
    return 0
  fi
  if [[ -n "$SCROLL_REGISTRY_USER" && -n "$SCROLL_REGISTRY_PASSWORD" ]]; then
    "$DRUID_BIN" login --host "$registry_host" --user "$SCROLL_REGISTRY_USER" --password "$SCROLL_REGISTRY_PASSWORD"
  fi
}

rewrite_registry_reference() {
  local value="$1"
  local prefix="$2"
  if [[ "$value" == "$runtime_image" || "$value" == "$steamcmd_image" ]]; then
    printf '%s' "$value"
    return
  fi
  printf '%s' "${value//artifacts.druid.gg\/druid-team/$prefix}"
}

# The registry can explicitly reject a manifest before accepting it when
# quota accounting is down. Keep the staged input and retry just that push.
publish_item() (
  local log delay status
  log=$(mktemp)
  trap 'rm -f -- "$log"' EXIT
  for delay in 30 60 120 240 480 600 0; do
    if "$@" 2>&1 | tee "$log"; then
      return 0
    else
      status=$?
    fi
    if ((delay == 0)) || ! grep -Eq '^Error: PUT "[^"]+/manifests/[^"]+": response status code 503: denied: .*reason:quota accounting unavailable; retry later' "$log"; then
      return "$status"
    fi
    echo "Registry quota accounting unavailable. Retrying this item in ${delay}s." >&2
    sleep "$delay"
  done
)

run() {
  local -a command=("$@")
  local index
  if [[ "${command[2]:-}" != "category" && -n "$SCROLL_PUSH_SOURCE_FILTER" && "${command[3]:-}" != *"$SCROLL_PUSH_SOURCE_FILTER"* ]]; then
    return 0
  fi

  # Add the optional suffix only to artifact tags. Category pushes are metadata
  # for the stable repository and do not get PR suffixes.
  if [[ -n "$SCROLL_TAG_SUFFIX" && "${command[0]:-}" == "druid" && "${command[1]:-}" == "push" && "${command[2]:-}" != "category" ]]; then
    local ref last
    ref="${command[2]}"
    last="${ref##*/}"
    if [[ "$last" == *:* ]]; then
      ref="${ref}${SCROLL_TAG_SUFFIX}"
    else
      ref="${ref}:${SCROLL_TAG_SUFFIX#-}"
    fi
    command[2]="$ref"
  fi

  local source="${command[3]:-}"
  if [[ "${command[2]:-}" == "category" ]]; then
    source="${command[5]:-}"
  fi
  local preserve_ui=0 stage_ui="$SCROLL_PUSH_UI" target_prefix="$registry_prefix"
  case "$source" in
    */asset-library/*|*/mcp-starter/*|*/cliproxyapi/*|*/hermes/*) stage_ui=0 ;;
    */spacedruids/*|*/spacedruids-multiplayer/*)
      if [[ -n "$SCROLL_DEMO_REGISTRY_NAMESPACE" ]]; then
        target_prefix="$registry_host/$SCROLL_DEMO_REGISTRY_NAMESPACE"
      fi
      ;;
  esac

  if [[ -f "$source/scroll.yaml" ]] && grep -q '^ui:' "$source/scroll.yaml"; then
    preserve_ui=1
  fi
  local coldstarter_placeholder="" coldstarter_reference=""
  if [[ "${command[2]:-}" != "category" && -f "$source/scroll.yaml" ]]; then
    coldstarter_placeholder=$(sed -nE 's|^ +image: (artifacts\.druid\.gg/druid-team/coldstarter-[a-z0-9]+:scroll-build)$|\1|p' "$source/scroll.yaml")
    if [[ -n "$coldstarter_placeholder" && "$SCROLL_PUSH_DRY_RUN" != "1" ]]; then
      if [[ "$SCROLL_COLDSTARTER_STAGE" == "off" ]]; then
        echo "Publication is closed for Wasm Scroll $source"
        return 0
      fi
      local game="${coldstarter_placeholder##*/coldstarter-}"
      game="${game%:scroll-build}"
      if [[ -z "$SCROLL_COLDSTARTER_REFERENCES" || ! -f "$SCROLL_COLDSTARTER_REFERENCES/$game" ]]; then
        echo "Missing published Wasm image for $source ($game)" >&2
        return 1
      fi
      coldstarter_reference=$(<"$SCROLL_COLDSTARTER_REFERENCES/$game")
      local expected_image="$registry_prefix/coldstarter-$game"
      if [[ ! "${coldstarter_reference#"$expected_image@"}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
        echo "Invalid Wasm image digest reference for $source ($game)" >&2
        return 1
      fi
    fi
  fi

  # The catalog intentionally uses production refs. Retarget them here for
  # local Harbor, staging, or PR namespaces without changing every push line.
  for index in "${!command[@]}"; do
    command[$index]="${command[$index]//artifacts.druid.gg\/druid-team\/druid:v0.1.257-steamcmd/$steamcmd_image}"
    command[$index]="${command[$index]//artifacts.druid.gg\/druid-team\/druid:v0.1.257/$runtime_image}"
    if [[ "${command[2]:-}" == "category" ]]; then
      command[$index]="${command[$index]//artifacts.druid.gg\/druid-team/$target_prefix}"
    else
      command[$index]="$(rewrite_registry_reference "${command[$index]}" "$target_prefix")"
    fi
  done
  if [[ "${command[0]:-}" == "druid" ]]; then
    command[0]="$DRUID_BIN"
  fi

  printf '%q ' "${command[@]}"
  printf '\n'
  if [[ "$SCROLL_PUSH_DRY_RUN" = "1" ]]; then
    return 0
  fi

  if [[ "${command[1]:-}" == "push" && "${command[2]:-}" != "category" ]] &&
    { [[ "$preserve_ui" == "1" || -n "$coldstarter_reference" ]] || [[ "$stage_ui" == "1" && -n "${command[3]:-}" ]]; }; then
    local staged_root
    mkdir -p "$repo_root/.builds"
    staged_root="$(mktemp -d "$repo_root/.builds/stage-XXXXXX")"
    staged_dirs+=("$staged_root")
    if [[ "$preserve_ui" == "1" ]]; then
      go run ./scripts/stage-scroll-ui --preserve-ui "${command[3]}" "$staged_root/artifact"
    elif [[ "$stage_ui" == "0" ]]; then
      cp -R "${command[3]}" "$staged_root/artifact"
    else
      local ui_bundle="$repo_root/ui/dist/app.wasm"
      case "${command[3]}" in
        */minecraft/*) ui_bundle="$repo_root/ui-minecraft/dist/app.wasm" ;;
      esac
      go run ./scripts/stage-scroll-ui "${command[3]}" "$staged_root/artifact" "$ui_bundle"
    fi
    if [[ -n "$coldstarter_reference" ]]; then
      local manifest="$staged_root/artifact/scroll.yaml"
      local content
      content=$(<"$manifest")
      if [[ "$content" != *"$coldstarter_placeholder"* ]]; then
        echo "Staging dropped the Wasm image reference for $source" >&2
        return 1
      fi
      printf '%s\n' "${content//"$coldstarter_placeholder"/"$coldstarter_reference"}" > "$manifest"
      "$DRUID_BIN" validate --strict "$staged_root/artifact"
    fi
    command[3]="$staged_root/artifact"
  fi

  publish_item "${command[@]}" &
  push_pids+=("$!")
  if ((${#push_pids[@]} >= SCROLL_PUSH_JOBS)); then
    wait_for_oldest_push
  fi
}

push_release_categories() {
  run druid push category artifacts.druid.gg/druid-team/scroll-asset-library asset-library ./scrolls/asset-library/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-mcp-starter mcp-starter ./scrolls/mcp-starter/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-cliproxyapi cliproxyapi ./scrolls/cliproxyapi/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-hermes hermes ./scrolls/hermes/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-spacedruids-multiplayer spacedruids-multiplayer ./scrolls/spacedruids-multiplayer/1.0.0/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-spacedruids spacedruids ./scrolls/spacedruids/1.0.0/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-minecraft-spigot minecraft ./scrolls/minecraft/minecraft-spigot/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-minecraft-vanilla minecraft ./scrolls/minecraft/minecraft-vanilla/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-minecraft-paper minecraft ./scrolls/minecraft/papermc/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-minecraft-forge minecraft ./scrolls/minecraft/forge/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-minecraft-cuberite minecraft ./scrolls/minecraft/cuberite/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-rust-oxide rust ./scrolls/rust/rust-oxide/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-rust-vanilla rust ./scrolls/rust/rust-vanilla/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-lgsm:pwserver palworld ./scrolls/lgsm/pwserver/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-lgsm:arkserver ark ./scrolls/lgsm/arkserver/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-lgsm:untserver unturned ./scrolls/lgsm/untserver/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-lgsm:dayzserver dayz ./scrolls/lgsm/dayzserver/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-lgsm:sdtdserver 7days ./scrolls/lgsm/sdtdserver/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-lgsm:gmodserver gmod ./scrolls/lgsm/gmodserver/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-lgsm:cs2server cs2 ./scrolls/lgsm/cs2server/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-lgsm:pzserver zomboid ./scrolls/lgsm/pzserver/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-lgsm:csgoserver csgo ./scrolls/lgsm/csgoserver/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-hytale:hytale-standalone hytale ./scrolls/hytale/hytale-standalone/.meta
  run druid push category artifacts.druid.gg/druid-team/scroll-hytale:hytale-druid-gg hytale ./scrolls/hytale/hytale-druid-gg/.meta
}

push_release_artifacts() {
  run druid push artifacts.druid.gg/druid-team/scroll-asset-library:1.0.0 ./scrolls/asset-library/1.0.0 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 1Gi --min-ram 512Mi --min-cpu 0.25 --category asset-library
  run druid push artifacts.druid.gg/druid-team/scroll-mcp-starter:1.0.0 ./scrolls/mcp-starter/1.0.0 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 1Gi --min-ram 512Mi --min-cpu 0.5 --category mcp-starter
  run druid push artifacts.druid.gg/druid-team/scroll-cliproxyapi:1.0.0 ./scrolls/cliproxyapi/1.0.0 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 1Gi --min-ram 512Mi --min-cpu 0.5 --category cliproxyapi
  run druid push artifacts.druid.gg/druid-team/scroll-hermes:1.0.0 ./scrolls/hermes/1.0.0 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 5Gi --min-ram 2Gi --min-cpu 0.5 --category hermes
  run druid push artifacts.druid.gg/druid-team/scroll-spacedruids-multiplayer:1.0.0 ./scrolls/spacedruids-multiplayer/1.0.0 -p http=8080/http -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 1Gi --min-ram 128Mi --min-cpu 0.1 --category spacedruids-multiplayer
  run druid push artifacts.druid.gg/druid-team/scroll-spacedruids:1.0.0 ./scrolls/spacedruids/1.0.0 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 1Gi --min-ram 128Mi --min-cpu 0.1 --category spacedruids
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.17 ./scrolls/minecraft/minecraft-spigot/1.17 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.17.1 ./scrolls/minecraft/minecraft-spigot/1.17.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.18 ./scrolls/minecraft/minecraft-spigot/1.18 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.18.1 ./scrolls/minecraft/minecraft-spigot/1.18.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.18.2 ./scrolls/minecraft/minecraft-spigot/1.18.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.19 ./scrolls/minecraft/minecraft-spigot/1.19 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.19.1 ./scrolls/minecraft/minecraft-spigot/1.19.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.19.2 ./scrolls/minecraft/minecraft-spigot/1.19.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.19.3 ./scrolls/minecraft/minecraft-spigot/1.19.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.19.4 ./scrolls/minecraft/minecraft-spigot/1.19.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.20.1 ./scrolls/minecraft/minecraft-spigot/1.20.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.20.2 ./scrolls/minecraft/minecraft-spigot/1.20.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.20.4 ./scrolls/minecraft/minecraft-spigot/1.20.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.20.6 ./scrolls/minecraft/minecraft-spigot/1.20.6 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.21.1 ./scrolls/minecraft/minecraft-spigot/1.21.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.21.3 ./scrolls/minecraft/minecraft-spigot/1.21.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.21.4 ./scrolls/minecraft/minecraft-spigot/1.21.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.21.5 ./scrolls/minecraft/minecraft-spigot/1.21.5 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.21.6 ./scrolls/minecraft/minecraft-spigot/1.21.6 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.21.8 ./scrolls/minecraft/minecraft-spigot/1.21.8 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.21.9 ./scrolls/minecraft/minecraft-spigot/1.21.9 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.21.10 ./scrolls/minecraft/minecraft-spigot/1.21.10 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.21.11 ./scrolls/minecraft/minecraft-spigot/1.21.11 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:26.1 ./scrolls/minecraft/minecraft-spigot/26.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:26.1.1 ./scrolls/minecraft/minecraft-spigot/26.1.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:26.1.2 ./scrolls/minecraft/minecraft-spigot/26.1.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:26.2 ./scrolls/minecraft/minecraft-spigot/26.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-spigot:26.3 ./scrolls/minecraft/minecraft-spigot/26.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.17 ./scrolls/minecraft/minecraft-vanilla/1.17 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.17.1 ./scrolls/minecraft/minecraft-vanilla/1.17.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.18 ./scrolls/minecraft/minecraft-vanilla/1.18 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.18.1 ./scrolls/minecraft/minecraft-vanilla/1.18.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.18.2 ./scrolls/minecraft/minecraft-vanilla/1.18.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.19 ./scrolls/minecraft/minecraft-vanilla/1.19 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.19.1 ./scrolls/minecraft/minecraft-vanilla/1.19.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.19.2 ./scrolls/minecraft/minecraft-vanilla/1.19.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.19.3 ./scrolls/minecraft/minecraft-vanilla/1.19.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.19.4 ./scrolls/minecraft/minecraft-vanilla/1.19.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.20.1 ./scrolls/minecraft/minecraft-vanilla/1.20.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.20.2 ./scrolls/minecraft/minecraft-vanilla/1.20.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.20.4 ./scrolls/minecraft/minecraft-vanilla/1.20.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.20.6 ./scrolls/minecraft/minecraft-vanilla/1.20.6 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.1 ./scrolls/minecraft/minecraft-vanilla/1.21.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.3 ./scrolls/minecraft/minecraft-vanilla/1.21.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.4 ./scrolls/minecraft/minecraft-vanilla/1.21.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.5 ./scrolls/minecraft/minecraft-vanilla/1.21.5 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.6 ./scrolls/minecraft/minecraft-vanilla/1.21.6 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.7 ./scrolls/minecraft/minecraft-vanilla/1.21.7 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.8 ./scrolls/minecraft/minecraft-vanilla/1.21.8 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.9 ./scrolls/minecraft/minecraft-vanilla/1.21.9 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.10 ./scrolls/minecraft/minecraft-vanilla/1.21.10 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:1.21.11 ./scrolls/minecraft/minecraft-vanilla/1.21.11 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:26.1 ./scrolls/minecraft/minecraft-vanilla/26.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:26.1.1 ./scrolls/minecraft/minecraft-vanilla/26.1.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:26.1.2 ./scrolls/minecraft/minecraft-vanilla/26.1.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:26.2 ./scrolls/minecraft/minecraft-vanilla/26.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-vanilla:26.3 ./scrolls/minecraft/minecraft-vanilla/26.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.17 ./scrolls/minecraft/papermc/1.17 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.17.1 ./scrolls/minecraft/papermc/1.17.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.18.1 ./scrolls/minecraft/papermc/1.18.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.18.2 ./scrolls/minecraft/papermc/1.18.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.19 ./scrolls/minecraft/papermc/1.19 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.19.1 ./scrolls/minecraft/papermc/1.19.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.19.2 ./scrolls/minecraft/papermc/1.19.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.19.3 ./scrolls/minecraft/papermc/1.19.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.19.4 ./scrolls/minecraft/papermc/1.19.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.20.1 ./scrolls/minecraft/papermc/1.20.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.20.2 ./scrolls/minecraft/papermc/1.20.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.20.4 ./scrolls/minecraft/papermc/1.20.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.20.6 ./scrolls/minecraft/papermc/1.20.6 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.1 ./scrolls/minecraft/papermc/1.21.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.3 ./scrolls/minecraft/papermc/1.21.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.4 ./scrolls/minecraft/papermc/1.21.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.5 ./scrolls/minecraft/papermc/1.21.5 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.6 ./scrolls/minecraft/papermc/1.21.6 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.7 ./scrolls/minecraft/papermc/1.21.7 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.8 ./scrolls/minecraft/papermc/1.21.8 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.9 ./scrolls/minecraft/papermc/1.21.9 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.10 ./scrolls/minecraft/papermc/1.21.10 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:1.21.11 ./scrolls/minecraft/papermc/1.21.11 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:26.1.1 ./scrolls/minecraft/papermc/26.1.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:26.1.2 ./scrolls/minecraft/papermc/26.1.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:26.2 ./scrolls/minecraft/papermc/26.2
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-paper:26.3 ./scrolls/minecraft/papermc/26.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.17.1 ./scrolls/minecraft/forge/1.17.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.18 ./scrolls/minecraft/forge/1.18 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.18.1 ./scrolls/minecraft/forge/1.18.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.18.2 ./scrolls/minecraft/forge/1.18.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.19 ./scrolls/minecraft/forge/1.19 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.19.1 ./scrolls/minecraft/forge/1.19.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.19.2 ./scrolls/minecraft/forge/1.19.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.19.3 ./scrolls/minecraft/forge/1.19.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.19.4 ./scrolls/minecraft/forge/1.19.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.20 ./scrolls/minecraft/forge/1.20 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.20.1 ./scrolls/minecraft/forge/1.20.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.20.2 ./scrolls/minecraft/forge/1.20.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.20.3 ./scrolls/minecraft/forge/1.20.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.20.4 ./scrolls/minecraft/forge/1.20.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.20.6 ./scrolls/minecraft/forge/1.20.6 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.1 ./scrolls/minecraft/forge/1.21.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.3 ./scrolls/minecraft/forge/1.21.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.4 ./scrolls/minecraft/forge/1.21.4 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.5 ./scrolls/minecraft/forge/1.21.5 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.6 ./scrolls/minecraft/forge/1.21.6 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.7 ./scrolls/minecraft/forge/1.21.7 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.8 ./scrolls/minecraft/forge/1.21.8 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.9 ./scrolls/minecraft/forge/1.21.9 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.10 ./scrolls/minecraft/forge/1.21.10 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:1.21.11 ./scrolls/minecraft/forge/1.21.11 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:26.1 ./scrolls/minecraft/forge/26.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:26.1.1 ./scrolls/minecraft/forge/26.1.1 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:26.1.2 ./scrolls/minecraft/forge/26.1.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:26.2 ./scrolls/minecraft/forge/26.2 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-forge:26.3 ./scrolls/minecraft/forge/26.3 -p main=25565 -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-minecraft-cuberite:latest ./scrolls/minecraft/cuberite/latest -p main=25565 -p webpanel=8080 -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category minecraft
  run druid push artifacts.druid.gg/druid-team/scroll-rust-oxide:latest ./scrolls/rust/rust-oxide/latest -p main=/udp -p query=/udp -p rcon -p rustplus -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd --min-disk 10Gi --min-ram 6Gi --min-cpu 1 --smart --category rust
  run druid push artifacts.druid.gg/druid-team/scroll-rust-vanilla:latest ./scrolls/rust/rust-vanilla/latest -p main=/udp -p query=/udp -p rcon -p rustplus -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd --min-disk 10Gi --min-ram 6Gi --min-cpu 1 --smart --category rust
  run druid push artifacts.druid.gg/druid-team/scroll-lgsm:pwserver ./scrolls/lgsm/pwserver -p main=8211/udp -p rcon=25575 -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd -m --min-disk 7Gi --min-ram 2Gi --min-cpu 0.5 --smart --category palworld
  run druid push artifacts.druid.gg/druid-team/scroll-lgsm:arkserver ./scrolls/lgsm/arkserver -p main=/udp -p query=/udp -p rcon -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd -m --min-disk 25Gi --min-ram 7Gi --min-cpu 0.5 --smart --category ark
  run druid push artifacts.druid.gg/druid-team/scroll-lgsm:untserver ./scrolls/lgsm/untserver -p main=/udp -p mainv6=27016 -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd -m  --min-disk 7Gi --min-ram 1Gi --min-cpu 0.5 --smart --category unturned
  run druid push artifacts.druid.gg/druid-team/scroll-lgsm:dayzserver ./scrolls/lgsm/dayzserver -p main=/udp -p battle-eye=2304/udp -p query=27016/udp -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd -m --min-disk 7Gi --min-ram 5Gi --min-cpu 1 --category dayz
  run druid push artifacts.druid.gg/druid-team/scroll-lgsm:sdtdserver ./scrolls/lgsm/sdtdserver -p main=26900/udp -p main2=26902/udp -p maintcp=26900 -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd -m --min-disk 20Gi --min-ram 2Gi --min-cpu 0.5 --category 7days
  run druid push artifacts.druid.gg/druid-team/scroll-lgsm:gmodserver ./scrolls/lgsm/gmodserver -p query=27005/udp -p main=/udp -p sourcetv=27020/udp -p steam=27015 -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd -m --min-disk 8Gi --min-ram 512Mi --min-cpu 0.25 --smart --category gmod
  run druid push artifacts.druid.gg/druid-team/scroll-lgsm:cs2server ./scrolls/lgsm/cs2server -p main=/udp -p rcon=27015 -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd -m --min-disk 38Gi --min-ram 1Gi --min-cpu 0.5 --smart --category cs2
  run druid push artifacts.druid.gg/druid-team/scroll-lgsm:pzserver ./scrolls/lgsm/pzserver -p main=/udp -p main2=/udp -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd -m --min-disk 3Gi --min-ram 512Mi --min-cpu 0.25 --smart --category zomboid
  run druid push artifacts.druid.gg/druid-team/scroll-lgsm:csgoserver ./scrolls/lgsm/csgoserver -p query=27005/udp -p main=27015/udp -p sourcetv=27020/udp -p steam=27015 -i artifacts.druid.gg/druid-team/druid:v0.1.257-steamcmd -m --smart --category csgo
  run druid push artifacts.druid.gg/druid-team/scroll-hytale:standalone ./scrolls/hytale/hytale-standalone -p main=5520/udp -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 10Gi --min-ram 4Gi --min-cpu 1 -m --smart --category hytale
  run druid push artifacts.druid.gg/druid-team/scroll-hytale:latest ./scrolls/hytale/hytale-druid-gg -p main=5520/udp -i artifacts.druid.gg/druid-team/druid:v0.1.257 --min-disk 10Gi --min-ram 4Gi --min-cpu 1 -m --smart --category hytale
}

login_if_configured

if [[ "$SCROLL_PUSH_CATEGORIES" = "1" ]]; then
  push_release_categories
  wait_for_push_phase || {
    result=$?
    echo "One or more category pushes failed." >&2
    exit "$result"
  }
fi

if [[ "$SCROLL_PUSH_ARTIFACTS" = "1" ]]; then
  push_release_artifacts
  wait_for_push_phase || {
    result=$?
    echo "One or more artifact pushes failed." >&2
    exit "$result"
  }
fi
