#!/bin/bash
. "$(dirname "$0")/lab.sh"
. tests/test_vm.sh
duration=${SOAK_SECONDS:-28800}
metrics=$(mktemp "$root/build/soak.XXXXXX")
echo "Samples in $metrics"
echo "seconds,cycle,rss_kib,cpu_percent,disk_kib,host_files,engine_files,containers,networks,volumes" >"$metrics"
cp -R tests/project "$lab/site"
c() { d compose -p soak -f "$lab/site/compose.yaml" "$@"; }
engine_files() {
  local count
  count=$(d info --format '{{.NFd}}')
  test "$count" -gt 0 || return 1
  echo "$count"
}
inventory() {
  d ps -aq | sort
  d network ls -q | sort
  d volume ls -q | sort
}
inventory >"$lab/before"
c up -d --wait --wait-timeout 180
for attempt in {1..90}; do c exec -T db psql -U postgres -Atc "SELECT count(*) FROM messages" >/dev/null 2>&1 && break; sleep 1; done
url="http://$(c port web 8080)/"
pid=$(test_vm_pid)
begin=$SECONDS
cycle=0
while [ "$cycle" = 0 ] || [ $((SECONDS-begin)) -lt "$duration" ]; do
  cycle=$((cycle+1))
  sed "s/original/round$cycle/" tests/project/src/server.js >"$lab/site/src/server.js"
  c exec -T db psql -U postgres -v ON_ERROR_STOP=1 -c "INSERT INTO messages(body) VALUES ('row$cycle')" >/dev/null
  c build worker >"$lab/build.log" 2>&1 || { cat "$lab/build.log"; exit 1; }
  test "$(c run --rm -T --no-deps worker echo "$cycle")" = "$cycle"
  "$vial" sleep soak >/dev/null
  "$vial" wake soak >/dev/null
  expected="round$cycle v1 row$cycle"
  for attempt in {1..80}; do
    page=$(curl --noproxy '*' -fs --max-time 2 "$url" || true)
    [ "$page" != "$expected" ] || break
    sleep 0.25
  done
  test "$page" = "$expected" || { echo "Expected $expected, got $page"; exit 1; }
  test "$(d ps -aq --filter label=com.docker.compose.project=soak | wc -l | tr -d ' ')" = 3
  read -r rss cpu <<<"$(ps -p "$pid" -o rss=,%cpu=)"
  disk=$(du -k "$lab/.vial/data.img" | awk '{print $1}')
  files=$(lsof -nP -p "$pid" -F f | grep -c '^f[0-9]')
  guest=$(engine_files)
  containers=$(d ps -aq | awk 'END {print NR}')
  networks=$(d network ls -q | awk 'END {print NR}')
  volumes=$(d volume ls -q | awk 'END {print NR}')
  echo "$((SECONDS-begin)),$cycle,$rss,$cpu,$disk,$files,$guest,$containers,$networks,$volumes" | tee -a "$metrics"
  # Compare successive windows after warmup. Allow normal cache fluctuations.
  awk -F, 'NR>6 {n++; for (j=3;j<=10;j++) a[j,n]=$j}
    END {if(n<30)exit; limit[3]=524288;limit[4]=30;limit[5]=1048576;limit[6]=32;limit[7]=16;limit[8]=limit[9]=limit[10]=0
      for(j=3;j<=10;j++){for(i=1;i<=10;i++){base[j]+=a[j,i];mid[j]+=a[j,n-20+i];last[j]+=a[j,n-10+i]}
        if(last[j]>mid[j] && mid[j]>base[j] && last[j]-base[j]>10*limit[j]){print "sustained growth in column "j;exit 1}}}' "$metrics"
  remaining=$((duration - (SECONDS-begin)))
  pause=${SOAK_PAUSE:-20}
  if [ "$remaining" -lt "$pause" ]; then pause=$remaining; fi
  if [ "$pause" -gt 0 ]; then sleep "$pause"; fi
done
test "$(c exec -T db psql -U postgres -Atc "SELECT count(*) FROM messages WHERE body='row'||id")" = "$cycle"
c down -v
test -z "$(d ps -aq --filter label=com.docker.compose.project=soak)"
inventory >"$lab/after"
diff -u "$lab/before" "$lab/after"
echo "ok: $cycle cycles, $(engine_files) engine descriptors after teardown, no containers, networks or volumes left behind"
