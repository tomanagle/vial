#!/bin/bash
LAB_MB=8192
. "$(dirname "$0")/lab.sh"
cp -R tests/daily/apps "$lab/apps"
c() { d compose -p daily -f "$lab/apps/compose.yaml" "$@"; }
check() {
  local url="http://$(c port "$1" "$2")$3"
  for attempt in {1..180}; do
    if curl -fs --noproxy '*' --max-time 10 "$url" -o "$lab/body" && { [ -z "$4" ] || grep -Eq "$4" "$lab/body"; }; then
      echo "ok: $1 $3 $4"; return
    fi
    sleep 1
  done
  c logs --tail 20 "$1"
  return 1
}
if [ "$#" = 0 ]; then set -- next worker wordpress search minio n8n; fi
for service in "$@"; do
  echo "Checking $service"
  if [ "$service" = minio ]; then c build minio; fi
  c up -d "$service"
  case "$service" in
    next)
      check next 3000 / before-postgres
      sed -i '' 's/before-/after-/' "$lab/apps/app/pages/index.js"
      check next 3000 / after-postgres ;;
    worker)
      for n in {1..120}; do
        if c exec -T worker python -c 'from tasks import check' 2>/dev/null; then break; fi
        sleep 1
      done
      c exec -T worker python -c 'from tasks import check; assert check.delay().get(timeout=30)'
      echo "ok: Celery executed the Django task" ;;
    wordpress) check wordpress 80 /wp-admin/install.php WordPress ;;
    search) check search 9200 /_cluster/health '"status":"green"|"status":"yellow"' ;;
    minio) check minio 9000 /minio/health/ready '' ;;
    n8n) check n8n 5678 /healthz ok ;;
    *) exit 1 ;;
  esac
  c down -v
done
