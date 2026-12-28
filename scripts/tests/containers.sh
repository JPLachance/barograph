#!/usr/bin/env bash
# Sourced by demo-stack.sh and e2e-stack.sh: runs barograph's services in containers on Linux, where
# Homebrew's programs for the Mac do not exist. The caller sets $repo and its temporary folder, $tmp.
# shellcheck disable=SC2034,SC2154  # the scripts that source this file set the two folders and use the images

# The latest versions, as Homebrew gives them to users.
VM_IMAGE=victoriametrics/victoria-metrics:latest
TELEGRAF_IMAGE=telegraf:latest
# The image points Grafana at folders of its own; grafana.ini's must win.
GRAFANA_CONTAINER=(--volume "$repo:$repo:ro" --entrypoint grafana --env GF_PATHS_PROVISIONING= --env GF_PATHS_DATA=
  --env GF_PATHS_LOGS= --env GF_PATHS_PLUGINS= grafana/grafana:latest)

need_docker() {
  if [[ "$(uname)" != Linux ]] || ! docker info >/dev/null 2>&1; then echo "needs Docker on Linux" >&2; exit 1; fi
}

# in_container <docker run option...> <image> <argument...>: as you, on this machine's network.
# It becomes docker, so that whoever stops it stops the service: call it with & or in ( ).
# It gets the settings of barograph and Grafana from the environment, by name: docker's arguments show no password.
in_container() {
  local name names=()
  while IFS= read -r name; do names+=(--env "$name"); done < <(env | sed -n 's/^\(BAROGRAPH_[A-Z_]*\|GF_[A-Z_]*\|HOME\)=.*/\1/p')
  exec docker run --network host --user "$(id -u):$(id -g)" --volume "$tmp:$tmp" "${names[@]}" "$@"
}
