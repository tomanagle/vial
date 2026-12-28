#!/bin/bash
# Exercise unmodified upstream checkouts. Override published ports only, so
# demo credentials never listen on the LAN or collide with a developer's app.
LAB_MB=8192
. "$(dirname "$0")/lab.sh"
checkout() {
  local dir=$lab/$1
  git init -q "$dir"
  git -C "$dir" remote add origin "https://github.com/$2.git"
  if [ -n "${4:-}" ]; then git -C "$dir" sparse-checkout set "$4"; fi
  git -C "$dir" fetch -q --filter=blob:none --depth=1 origin "$3"
  git -C "$dir" checkout -q --detach FETCH_HEAD
}
compose() { d compose -p upstream -f "$file" -f "$lab/ports.yml" "$@"; }
ports() {
  echo services: >"$lab/ports.yml"
  for entry in "$@"; do
    printf '  %s:\n    ports: !override ["127.0.0.1::%s"]\n' "${entry%:*}" "${entry#*:}" >>"$lab/ports.yml"
  done
}
probe() {
  local url="http://$(compose port "$1" "$2")$3"
  for i in {1..120}; do
    if curl --noproxy '*' --max-time 4 -fsS ${headers[@]+"${headers[@]}"} "$url" -o "$lab/response" 2>/dev/null && grep -qi "$4" "$lab/response"; then echo "ok: $1 $3"; return; fi
    sleep 1
  done
  compose ps -a
  compose logs --tail 8 "$1"
  return 1
}
cycle() {
  compose up -d --wait --wait-timeout 240
  "$@"
  compose restart
  "$@"
  compose down -v
}
dashboards() { probe prometheus 9090 /-/ready Ready; probe grafana 3000 /api/health '"database": *"ok"'; }
if [ "$#" = 0 ]; then set -- dashboards django wordpress supabase sail; fi
for example in "$@"; do
  headers=()
  echo "Checking $example"
  if [[ "$example" =~ ^(dashboards|django|wordpress)$ ]] && [ ! -d "$lab/awesome" ]; then
    checkout awesome docker/awesome-compose 2fee7d3e736cd8a6576bdbc8ac8b85508b5f5959
  fi
  case "$example" in
    dashboards)
      file=$lab/awesome/prometheus-grafana/compose.yaml
      ports prometheus:9090 grafana:3000
      cycle dashboards ;;
    wordpress)
      file=$lab/awesome/wordpress-mysql/compose.yaml
      ports wordpress:80
      cycle probe wordpress 80 /wp-admin/install.php WordPress ;;
    django)
      file=$lab/awesome/django/compose.yaml
      ports web:8000
      compose up -d --build
      compose exec -T web python manage.py migrate --noinput
      cycle probe web 8000 / Django ;;
    supabase)
      checkout supabase supabase/supabase 9da172edac98ba338cbd30c08e140fe07745c12a docker
      file=$lab/supabase/docker/docker-compose.yml
      cp "$lab/supabase/docker/.env.example" "$lab/supabase/docker/.env"
      ports api-gw:8000 supavisor:5432
      headers=(-H "apikey: $(sed -n 's/^ANON_KEY=//p' "$lab/supabase/docker/.env")")
      cycle probe api-gw 8000 /auth/v1/health GoTrue ;;
    sail)
      checkout sail laravel/sail f2b5a792b186dc70848e5abc0780fd875b86ff02
      d build --build-arg WWWGROUP=1000 -t local/sail "$lab/sail/runtimes/8.4"
      d run --rm -w /tmp -e WWWUSER=1000 local/sail bash -ec '
        composer create-project laravel/laravel shop --no-interaction
        cd shop && php artisan migrate --force && php artisan test' ;;
    *) echo "Unknown project $example" >&2; exit 1 ;;
  esac
done
