#!/bin/bash
. "$(dirname "$0")/lab.sh"
mkdir -p "$lab/build/src"
cd "$lab/build"
# Only the ephemeral identity is handed to BuildKit.
ssh-keygen -t ed25519 -N '' -q -f "$lab/id"
cat >Dockerfile <<'DOCKER'
FROM alpine:3.22
RUN apk add --no-cache openssh-client
RUN --mount=type=ssh,required=true ssh-add -L > /public
RUN --mount=type=cache,target=/cache echo kept >/cache/x
RUN --mount=type=cache,target=/cache grep kept /cache/x
COPY src /src
CMD ["sleep","300"]
DOCKER
echo before >src/text
d build --ssh "default=$lab/id" -t watch-local .
test "$(d run --rm watch-local cat /public | cut -d' ' -f2)" = "$(cut -d' ' -f2 "$lab/id.pub")"
d run --rm watch-local sh -ec 'test -z "$SSH_AUTH_SOCK"; test ! -e /cache/x'
echo "ok: SSH and cache mounts"
cat >compose.yaml <<'YAML'
services:
  web:
    image: watch-local
    develop:
      watch:
        - action: sync
          path: ./src
          target: /src
YAML
d compose up -d
docker --context vial compose watch --no-up >"$lab/watch" 2>&1 &
watcher=$!
stop_watching() {
  kill -TERM "$watcher" 2>/dev/null || true
  wait "$watcher" || true
}
trap 'result=$?; stop_watching; finish_lab "$result"' EXIT
for i in {1..60}; do
  kill -0 "$watcher" 2>/dev/null || { cat "$lab/watch"; exit 1; }
  echo "edited-$i" >src/text
  sleep .5
  if d compose exec -T web grep -qx "edited-$i" /src/text; then break; fi
done
d compose exec -T web grep -qx "edited-$i" /src/text
trap finish_lab EXIT
stop_watching
d compose down
echo "ok: compose watch"
# Private registry and disposable Docker credential helper.
echo 'me:$2y$05$OR3dUnZ4LlpTNsuhpYBG2e8LCDcwRILqgZo8.P7ItqVIoXEvaNpC.' >"$lab/users"
d run -d --name registry -p 127.0.0.1::5000 -v "$lab/users:/users:ro" -e REGISTRY_AUTH=htpasswd \
  -e REGISTRY_AUTH_HTPASSWD_REALM=test -e REGISTRY_AUTH_HTPASSWD_PATH=/users registry:2
to=localhost:$(d port registry 5000 | cut -d: -f2)
mkdir "$lab/bin"
export PATH="$lab/bin:$PATH"
cat >"$lab/bin/docker-credential-fixture" <<'HELPER'
#!/bin/sh
test "$1" = get || exit 1
echo used >>"$HOME/helper-log"
echo '{"Username":"me","Secret":"secret"}'
HELPER
chmod +x "$lab/bin/docker-credential-fixture"
printf '{"credHelpers":{"%s":"fixture"}}\n' "$to" >"$lab/.docker/config.json"
d tag watch-local "$to/team/web:1"
d push "$to/team/web:1"
d rmi "$to/team/web:1" watch-local
# No cached local tag can satisfy the build. Resolve with the temporary
# credential helper and read the result without the registry.
printf 'FROM %s/team/web:1\nRUN cp /src/text /result\n' "$to" |
  d build --pull --no-cache -t private-build -
test "$(d run --rm --network none private-build cat /result)" = before
d pull "$to/team/web:1"
test "$(wc -l <"$lab/helper-log")" -ge 2
d rm -f registry
test "$(d run --rm --pull never --network none "$to/team/web:1" cat /src/text)" = before
echo "ok: registry helper and offline cached image"
