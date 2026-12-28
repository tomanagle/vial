# Runs a project with Docker Compose, for docker.sh, which has the functions this uses.

composing() {
  local here=$HOME/shop; mkdir -p "$here/site"; echo "<h1>Shop</h1>" >"$here/site/index.html"; echo secret >"$here/token"
  echo 'while :; do printf "HTTP/1.0 200 OK\r\n\r\n%s\n" "$(cat /site/index.html)" | nc -l -p 80 >/dev/null; done' >"$here/site/serve.sh"
  cat >"$here/compose.yaml" <<Y
services:
  db:
    image: $image
    command: sh -c "echo starting; sleep 0.5; echo kept >> /data/x; touch /ready; exec sleep 1000"
    init: true
    volumes: [data:/data]
    healthcheck: { test: [CMD, test, -e, /ready], interval: 1s, start_period: 5s, start_interval: 100ms }
  setup:
    image: $image
    command: test -e /data/x
    volumes: [data:/data]
    depends_on: { db: { condition: service_healthy } }
  web:
    image: $image
    command: sh /site/serve.sh
    init: true
    volumes: ["./site:/site:ro"]
    depends_on: { setup: { condition: service_completed_successfully } }
    networks: { default: {}, back: { aliases: [front] } }
    ports: ["127.0.0.1::80"]
  worker:
    image: $image
    command: sh -c "trap exit TERM; while :; do sleep 0.05; done"
    environment: { MODE: "\${MODE:-first}" }
    secrets: [token]
    configs: [{ source: conf, target: /etc/conf }]
    networks: [back]
    depends_on: [web]
  side: { image: $image, command: sleep 1000, network_mode: "service:web", init: true }
secrets: { token: { file: ./token } }
configs: { conf: { content: "x=1" } }
networks: { back: { internal: true } }
volumes: { data: {} }
Y
  c() { (cd "$here" && COMPOSE_PROGRESS=quiet d compose "$@"); }
  is "docker compose up" "$(c up -d --scale worker=2 2>&1; c ps -a --format '{{.Name}} {{.State}} {{.ExitCode}} {{.Health}}' | sed 's/ *$//' | sort)" "shop-db-1 running 0 healthy
shop-setup-1 exited 0
shop-side-1 running 0
shop-web-1 running 0
shop-worker-1 running 0
shop-worker-2 running 0"
  is "its published port" "$(curl -s "$(c port web 80)")" "<h1>Shop</h1>"
  is "its names" "$(c exec -T worker wget -qO- http://front)" "<h1>Shop</h1>"
  is "the network of another service" "$(c exec -T side wget -qO- http://localhost)" "<h1>Shop</h1>"
  is "its secrets, configs and environment" "$(c exec -T worker sh -c 'cat /run/secrets/token /etc/conf; echo; echo $MODE')" "secret
x=1
first"
  local before; before=$(c ps -q db)
  is "changing one service leaves the others alone" "$(MODE=second c up -d 2>&1; c exec -T worker sh -c 'echo $MODE'; [ "$(c ps -q db)" = "$before" ] && echo same)" "second
same"
  is "docker compose run" "$(c run --rm -T --no-deps worker echo alone 2>/dev/null)" alone
  is "docker compose cp" "$(c cp token worker:/tmp/copied 2>/dev/null; c exec -T worker cat /tmp/copied)" secret
  is "docker compose restart" "$(c restart -t 1 db 2>&1; c exec -T db sh -c 'until [ $(wc -l < /data/x) = 2 ]; do sleep 0.05; done; cat /data/x')" "kept
kept"
  is "docker compose logs" "$(c logs --no-log-prefix db)" "starting
starting"
  is "docker compose down" "$(c down -v -t 1 2>&1; d ps -a --filter label=com.docker.compose.project=shop --format '{{.Names}} {{.Status}}'; { d volume ls -q; d network ls --format '{{.Name}}'; } | grep ^shop_)" ""
}
