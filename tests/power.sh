#!/bin/bash
# What's left on the VM's disk after a power cut. Records everything that viald writes to the disk while containers use it,
# and then makes the disk as it would have been after a cut, at hundreds of moments, and checks each one: the file system,
# a database, files that programs saved with care, and what Vial itself keeps. In the end, Vial starts with a few of them.
#
#   tests/power.sh [SECONDS [CUTS [FORGET]]]
#
# SECONDS is how long to record. FORGET is for testing the test: how many of 100 flushes should not count, or `waiting` if
# none of them should count as one that waited for the drive. All disks are in this Mac's memory. What a real drive does with
# its cache is for macOS to know: this checks that we ask for the right thing.
set -u
cd "$(dirname "$0")/.." || exit 1
seconds=${1:-5} cuts=${2:-240} forget=${3:-0} seed=${SEED:-$RANDOM}
export HOME="$PWD/build/power-home"
unset DOCKER_HOST DOCKER_CONFIG DOCKER_CONTEXT VIAL_HOME
vial="$PWD/build/app/bin/vial" image=alpine:3.22 database=postgres:17-alpine intel=alpine:3.21
failed=0

"$vial" stop >/dev/null 2>&1
. tests/memory_disk.sh
trap '"$vial" stop >/dev/null 2>&1; [ -n "${STAY:-}" ] || cleanup_memory_disks || exit 1' EXIT
d() { docker --context vial "$@"; }
say() { echo "$1: $2"; [ "$1" = ok ] || failed=1; }
start() { "$vial" start "$@" >/dev/null || { say FAILED start; exit 1; }; }

make_memory_disk vial-power-test 12288
at=$(memory_disk_path vial-power-test)
rm -rf "$PWD/build/power-home"
mkdir -p "$HOME/.docker/cli-plugins" $at/vial $at/tools $at/kept $at/heard
ln -s $at/vial "$HOME/.vial"
# Without the plugins, `vial start` downloads them.
touch "$HOME/.docker/cli-plugins/docker-compose" "$HOME/.docker/cli-plugins/docker-buildx"
cc -O2 -Wall -Wextra -dynamiclib -o $at/tools/record.dylib tests/power/record.c || exit 1

# What's there before.
start
d pull -q $image >/dev/null; d pull -q $database >/dev/null; d run --rm -v "$PWD/tests/power:/in:ro" -v $at/tools:/out $image \
  sh -c 'apk add -q gcc musl-dev linux-headers && for p in ledger replay; do gcc -O2 -static -pthread -o /out/$p /in/$p.c || exit 1; done' || { say FAILED compiling; exit 1; }
cp tests/power/check.sh $at/tools
d pull -q --platform linux/amd64 $intel >/dev/null
d run --name tools $database apk add -q e2fsprogs jq && d commit tools checks >/dev/null && d rm tools >/dev/null || { say FAILED "the tools"; exit 1; }
d run -d --name db -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_INITDB_ARGS=--data-checksums -v db:/var/lib/postgresql/data $database >/dev/null
for _ in $(seq 200); do d exec db pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1 && break; sleep 0.1; done
d exec db pgbench -q -i -s 2 -U postgres postgres >/dev/null 2>&1 || { say FAILED "the database"; exit 1; }
d volume create ledger >/dev/null
# Files that are named after their checksums, for containers that change who owns them. Linux copies each one for that.
d run --name named $image sh -c 'mkdir /named; cd /named; for i in $(seq 150); do head -c $((RANDOM * 4)) /dev/urandom >new; mv new $(sha256sum new | cut -c 1-64); done' && d commit named named >/dev/null && d rm named >/dev/null
d stop db >/dev/null
"$vial" stop >/dev/null
cp -c $at/vial/data.img $at/before.img

# The same VM again, and now everything counts.
DYLD_INSERT_LIBRARIES=$at/tools/record.dylib RECORD=$at/recording start
d start db >/dev/null
for _ in $(seq 200); do d exec db pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1 && break; sleep 0.1; done
d exec db pgbench -c 6 -j 3 -T "$seconds" -U postgres postgres >$at/pgbench 2>&1 &
d run --rm -v ledger:/l -v $at/tools:/tools:ro -v $at/heard:/heard $image /tools/ledger write /l "$seconds" /heard/told &
d run --rm --platform linux/amd64 $intel sh -c 'for i in 1 2 3; do ls -lR /etc | sort | md5sum; apk info; tar -c /etc | gzip | wc -c; sleep 1; done' >/dev/null &
end=$((SECONDS + seconds)); n=0
while [ $SECONDS -lt $end ]; do
  n=$((n + 1)); d run -d --name "c$n" -v "v$n:/v" $image sh -c 'echo hello >/v/a' >/dev/null; d network create "n$n" >/dev/null
  [ $n -le 5 ] || { d rm -f "c$((n - 5))"; d volume rm "v$((n - 5))"; d network rm "n$((n - 5))"; } >/dev/null
done &
end3=$((SECONDS + seconds)); k=0
while [ $SECONDS -lt $end3 ]; do k=$((k + 1)); d run --name "u$k" named sh -c 'for f in /named/*; do chown 7 $f; done'; [ $k -le 4 ] || d rm "u$((k - 4))"; done >/dev/null &
# Images with files that are named after their checksums. Each takes the name `sums` from the one before.
end=$((SECONDS + seconds)); m=0
while [ $SECONDS -lt $end ]; do
  m=$((m + 1))
  d run --name "m$m" $image sh -c 'mkdir -p /sums; cd /sums; for i in $(seq 40); do head -c $((RANDOM * 20)) /dev/urandom >new; mv new $(sha256sum new | cut -c 1-64); done'
  d commit "m$m" sums; d rm "m$m"; d save sums >$at/sums.tar; d rmi sums; d load <$at/sums.tar
done >/dev/null
wait
n=$(d ps -aq --filter name=c | wc -l | tr -d ' ')
# What a container saves in a folder of the Mac has to be there for good, too, and a new name in it.
d run --rm -v $at/heard:/heard $image sh -c 'echo x >/heard/file && fsync /heard/file && mkdir /heard/folder && fsync /heard/folder'
got=$(sort -u $at/recording.saved 2>/dev/null | sed "s|^$at/||" | tr '\n' ' ')
if [ "$got" = "heard/file heard/folder " ]; then say ok "saving in a folder of the Mac"; else say FAILED "saving in a folder of the Mac: $got"; fi
[ -s $at/recording ] || { say FAILED "nothing was recorded"; exit 1; }
echo "$n containers left, $m images, and $(awk '/transactions actually/ { print $NF }' $at/pgbench) transactions of the database, $(du -m $at/recording | cut -f 1) MB"
"$vial" stop >/dev/null

# Another VM looks at it.
rm $at/vial/data.img && mv $at/before.img $at/vial/data.img
start
if d run --rm --privileged --tmpfs /t:exec,size=14g -v $at:/w -v $at/tools:/tools:ro -e KEEP=/w/kept checks \
  sh -c "/tools/replay /w/recording /t $cuts 6 $seed $forget sh /tools/check.sh; result=\$?; sort -n /t/transactions | tail -1 | sed 's/\$/ transactions at most/'; sort -n /t/entries | tail -1 | sed 's/\$/ at most/'; echo \"\$(wc -l </t/translations) times whole translations, \$(wc -l </t/layers) times layers of new images, \$(awk '{ n += \$1 } END { print n }' /t/copies) copies of files\"; exit \$result" >$at/said 2>&1
then say ok "$(tail -4 $at/said | tr '\n' ',')"; else say FAILED "with seed $seed"; grep -v '^ ' $at/said | head -40; tail -4 $at/said; fi
"$vial" stop >/dev/null

# Vial has to start with them, too, and know what it had.
for disk in $at/kept/*.img; do
  mv -f "$disk" $at/vial/data.img
  start
  got=$(d run --rm $image echo works 2>&1; [ -z "$(d images -q sums)" ] || d run --rm sums sh -c 'cd /sums; for f in *; do [ "$(sha256sum <$f | cut -c 1-64)" = $f ] || echo "$f is wrong"; done' 2>&1
    d ps -aq >/dev/null && d volume inspect ledger db --format '{{.Name}}' 2>&1; d start db 2>&1; d network ls -q >/dev/null || echo "no networks")
  "$vial" stop >/dev/null
  if [ "$got" = "works
ledger
db
db" ]; then say ok "Vial after $(basename "$disk" .img)"; else say FAILED "Vial after $(basename "$disk" .img): $got"; fi
done
exit $failed
