# Sourced by the daily development checks. Give each run its own disk and
# Docker client config. Never use a developer's context, credentials or SSH agent.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
root=$PWD
vial=$root/build/app/bin/vial
plugins=$HOME/.docker/cli-plugins
unset DOCKER_HOST DOCKER_CONFIG DOCKER_CONTEXT DOCKER_AUTH_CONFIG VIAL_HOME SSH_AUTH_SOCK BUILDX_BUILDER DOCKER_TLS_VERIFY DOCKER_CERT_PATH COMPOSE_FILE COMPOSE_PROJECT_NAME
export VIAL_DOMAINS=off COMPOSE_PROGRESS=quiet
lab=$(mktemp -d "$root/build/lab.XXXXXX")
export HOME=$lab
d() { docker --context vial "$@"; }
finish_lab() {
  local result=${1:-$?}
  trap - EXIT
  cd "$root"
  if [ "$result" != 0 ]; then
    d ps -a || true
    tail -20 "$lab/.vial/run/viald.log" || true
  fi
  if "$vial" stop; then rm -rf "$lab"; else echo "Check VM in $lab" >&2; exit 1; fi
  exit "$result"
}
trap finish_lab EXIT
mkdir -p "$lab/.docker/cli-plugins"
for name in docker-compose docker-buildx; do
  if [ -x "$plugins/$name" ]; then ln -s "$plugins/$name" "$lab/.docker/cli-plugins/$name"; fi
done
start_lab() {
  "$vial" start ${LAB_DISK:+--disk "$LAB_DISK"} --cpus "${LAB_CPUS:-4}" --memory "${LAB_MB:-4096}"
  test "$(d context inspect vial --format '{{.Endpoints.docker.Host}}')" = "unix://$lab/.vial/run/docker.sock"
}
if [ "${LAB_SMALL_DISK:-}" = 1 ]; then
  mkdir -p "$lab/.vial"
  cp -c build/empty.ext4 "$lab/.vial/data.img"
  test "$(stat -f %z "$lab/.vial/data.img")" = 1073741824
fi
start_lab
# Optional tar produced by docker image save. Test disks stay independent.
if [ -n "${LAB_IMAGES:-}" ]; then d load -i "$LAB_IMAGES"; fi
