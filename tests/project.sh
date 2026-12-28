#!/bin/bash
# A real project with a code watcher, an image we rebuild and a persistent database.
# PREVIOUS_VIAL may point to an older installation's bin/vial for an upgrade test.
set -euo pipefail
cd "$(dirname "$0")/.."
. tests/test_vm.sh
current="$PWD/build/app/bin/vial"
vial=${PREVIOUS_VIAL:-$current}
plugins="$HOME/.docker/cli-plugins"
work=$(mktemp -d "$PWD/build/project.XXXXXX")
export HOME="$work"
unset DOCKER_CONFIG DOCKER_HOST DOCKER_CONTEXT VIAL_HOME
export VIAL_DOMAINS=off COMPOSE_PROGRESS=quiet
project="$HOME/project"
d() { docker --context vial "$@"; }
compose() { d compose -p daily -f "$project/compose.yaml" "$@"; }
cleanup() {
  local result=$?
  trap - EXIT
  if [ "$result" -ne 0 ]; then
    compose ps -a || true
    compose logs --tail 20 || true
    tail -30 "$HOME/.vial/run/viald.log" || true
  fi
  if ! "$vial" stop >/dev/null 2>&1; then
    echo "Check the test VM before removing $work" >&2
    exit 1
  fi
  rm -rf "$work"
  exit "$result"
}
trap cleanup EXIT
mkdir -p "$HOME/.docker/cli-plugins"
for name in docker-compose docker-buildx; do
  if [ -x "$plugins/$name" ]; then ln -s "$plugins/$name" "$HOME/.docker/cli-plugins/$name"; fi
done
cp -R tests/project "$project"
sql() { compose exec -T db psql -U postgres -At -v ON_ERROR_STOP=1 -c "$1"; }
expect_page() {
  local url answer="" attempt
  url="http://$(compose port web 8080)/"
  for attempt in {1..100}; do
    answer=$(curl --noproxy '*' -fm 2 -s "$url" || true)
    if [ "$answer" = "$1" ]; then echo "ok: $answer"; return; fi
    sleep 0.2
  done
  echo "Expected '$1', got '$answer' at $url" >&2
  return 1
}
up() { compose up -d --wait --wait-timeout 90; }
"$vial" start
test "$(d context inspect vial --format '{{.Endpoints.docker.Host}}')" = "unix://$HOME/.vial/run/docker.sock"
d compose version
d buildx version
compose build worker
up
expect_page "original v1 "
sql "INSERT INTO messages(body) VALUES ('first')"
expect_page "original v1 first"

if [ "$vial" != "$current" ]; then
  echo "Testing an upgrade from $vial"
  "$vial" stop
  vial="$current"
  "$vial" start
  up
  test "$(sql 'SELECT body FROM messages ORDER BY id')" = first
  expect_page "original v1 first"
fi

# Check permissions in the running web service before editing its source from the Mac.
compose exec -T web sh -ec '
  test "$(id -u)" != 0
  grep -Eq "^NoNewPrivs:[[:space:]]+1$" /proc/self/status
  grep -Eq "^CapEff:[[:space:]]+0+$" /proc/self/status
  grep -Eq "^Seccomp:[[:space:]]+2$" /proc/self/status
  for path in /src/server.js /output/latest /tmp/unexpected; do
    if (echo unexpected >>"$path") 2>/dev/null; then
      echo "write should have been refused at $path" >&2
      exit 1
    fi
  done
'
echo "ok: unprivileged process, seccomp, no new privileges and read-only mounts"
web=$(compose ps -q web)
db=$(compose ps -q db)
sed -i '' 's/"original"/"edited"/' "$project/src/server.js"
expect_page "edited v1 first"
sed -i '' 's/v1 /v2 /' "$project/worker/worker.sh"
compose up -d --build --no-deps worker
expect_page "edited v2 first"
test -n "$web"
test -n "$db"
test "$web" = "$(compose ps -q web)"
test "$db" = "$(compose ps -q db)"
echo "ok: code reload and worker rebuild left the web and database containers in place"

compose down
"$vial" stop
"$vial" start
up
test "$(sql 'SELECT body FROM messages ORDER BY id')" = first
sql "INSERT INTO messages(body) VALUES ('second')"
expect_page "edited v2 second"

# Stop only this disposable VM after PostgreSQL acknowledges another commit.
pid=$(test_vm_pid)
sql "INSERT INTO messages(body) VALUES ('third')"
kill -KILL "$pid"
for attempt in {1..100}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
"$vial" start
up
test "$(sql "SELECT string_agg(body, ',' ORDER BY id) FROM messages")" = first,second,third
expect_page "edited v2 third"
echo "ok: committed rows, source changes and rebuilt worker survived the crash"
compose down -v
