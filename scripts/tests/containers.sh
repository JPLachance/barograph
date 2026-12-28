#!/usr/bin/env bash
# Sourced by demo-stack.sh and e2e-stack.sh: runs barograph's services in containers on Linux, where
# Homebrew's programs for the Mac do not exist. The caller sets $repo and sources common.sh.
# The images are others' programs, so each one is pinned, and gets only the files that it needs.
# A Mac tests the newest versions, from Homebrew: when it finds a problem, update these too.
# shellcheck disable=SC2154  # the caller sets it
VM_IMAGE=victoriametrics/victoria-metrics@sha256:96d3d5b7f49e031b9fab57f4972ac792486fa0efa562bcc3b3113dffb6e1ea14
GRAFANA_IMAGE=grafana/grafana@sha256:5733544633c2af3000acf7cb689848aaa9a87f8562d15e3f27b3f0f1341263a7
TELEGRAF_IMAGE=telegraf@sha256:ee9a722c3624091e0cd106ebcd3197924d5f54c329f9011c3a392abf96790c6e

need_docker() {
  if [[ "$(uname)" != Linux ]] || ! docker info >/dev/null 2>&1; then echo "needs Docker on Linux" >&2; exit 1; fi
}

# Before a wait starts: a download can take longer than a service gets to start.
get_images() { for image in "$VM_IMAGE" "$GRAFANA_IMAGE" "$TELEGRAF_IMAGE"; do docker pull --quiet "$image" >/dev/null; done; }

# container <victoriametrics|grafana|telegraf> <docker run option...> -- <argument...>: as you, on this machine's network.
# It becomes docker, so that whoever stops it stops the service: call it with & or in ( ).
# It gets the settings of barograph and Grafana from the environment, by name: docker's arguments show no password.
container() {
  local service="$1" options=() name file; shift
  while [[ "$1" != -- ]]; do options+=("$1"); shift; done; shift
  while IFS= read -r name; do options+=(--env "$name"); done < <(env | sed -n 's/^\(BAROGRAPH_[A-Z_]*\|GF_[A-Z_]*\)=.*/\1/p')
  read_only() { for file in "$@"; do options+=(--volume "$file:$file:ro"); done; }
  case "$service" in
    victoriametrics)
      options+=(--volume "$BAROGRAPH_VAR/victoriametrics:$BAROGRAPH_VAR/victoriametrics")
      read_only "$VM_PASSWORD_FILE" "$VM_ADMIN_KEY_FILE" "$VM_CACHE_KEY_FILE"
      options+=("$VM_IMAGE") ;;
    grafana)
      options+=(--volume "$BAROGRAPH_VAR/grafana:$BAROGRAPH_VAR/grafana")
      read_only "$repo/config/grafana" "$repo/dashboards" "$GRAFANA_METRICS_PASSWORD_FILE"
      # The image points Grafana at folders of its own; grafana.ini's must win.
      options+=(--env GF_PATHS_PROVISIONING= --env GF_PATHS_DATA= --env GF_PATHS_LOGS= --env GF_PATHS_PLUGINS=)
      options+=(--entrypoint grafana "$GRAFANA_IMAGE") ;;
    telegraf)
      read_only "$repo/config/telegraf.conf"
      options+=(--entrypoint telegraf "$TELEGRAF_IMAGE") ;;
  esac
  exec docker run --network host --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges "${options[@]}" "$@"
}
