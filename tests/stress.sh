#!/bin/bash
# Uses the VM's memory, its disk, folders that it shares with the Mac and the network all at once, while a program
# sleeps and wakes up, and while the VM takes memory from the Mac and gives it back all the time. Checks every byte, and
# that nothing gets killed or refused memory. Then the memory has to go back, and the space of deleted files
# too. Everything it makes is in build/stress-home, and what it writes all the time is on a disk in memory.
#
#   tests/stress.sh [SECONDS [SIZE:USED:MOST | busy]...]
#
# SECONDS is for each machine, and 40 if you don't say. A machine has SIZE MB, of which programs use up to USED,
# and once MOST. Without any, it tries one with 8 GB, and one with 3 GB, which is hardly enough. `busy` is 20 seconds
# on a Mac that has more to do than it has CPUs, which also comes last without any.
set -u
cd "$(dirname "$0")/.." || exit 1
seconds=${1:-40}
shift
[ $# -gt 0 ] || set -- 8192:5500:7200 3072:2200:2600 busy
export HOME="$PWD/build/stress-home"
unset DOCKER_HOST DOCKER_CONFIG DOCKER_CONTEXT VIAL_HOME
vial="$PWD/build/app/bin/vial"
image=alpine:3.22
port=18470
failed=
guard=

"$vial" stop >/dev/null 2>&1
rm -rf "$HOME"
. tests/memory_disk.sh
trap '[ -z "$guard" ] || kill $guard 2>/dev/null; "$vial" stop >/dev/null 2>&1; remove_memory_disk vial-stress-test' EXIT
make_memory_disk vial-stress-test 8192
mkdir -p "$HOME/.docker/cli-plugins" "$HOME/tools" /Volumes/vial-stress-test/vial
ln -s /Volumes/vial-stress-test/vial "$HOME/.vial"
# Without the plugins, `vial start` downloads them.
touch "$HOME/.docker/cli-plugins/docker-compose" "$HOME/.docker/cli-plugins/docker-buildx"

d() { docker --context vial "$@"; }
say() { echo "$1: $2"; [ "$1" = ok ] || failed=1; }
root() { d run --rm --privileged "$image" sh -c "$1"; }
# How much the VM has copied between containers and the Mac so far, in MB.
copied() { d run --rm --privileged --pid host "$image" sh -c 'cat $(pidof agent | sed "s|[0-9]*|/proc/&/io|g")' | awk '/^rchar/ { n += $2 } END { print int(n / 1000000) }'; }
# How often macOS had no memory for a packet so far, not even between two programs on the Mac. It then sends the packet
# again, but it gives a connection up after a few of those in a row.
refused() { netstat -m | awk '/requests for memory denied/ { print $1 }'; }
# How long half of the answers may take when nothing else runs, in microseconds. It's about 40. When the Mac has a lot
# to do, two programs of its own also wait longer for each other, and we can't be better than those.
patience() {
  local own; own=$("$HOME/tools/questions" ask 127.0.0.1 $((port + 3)) 1 1 2>&1 | sed -n 's/.* answers in \([0-9]*\) us.*/\1/p')
  echo $((${own:-0} * 10 > 500 ? own * 10 : 500))
}
# How much of the Mac's memory the VM uses, in MB.
used() {
  local pid; pid=$(pgrep -f "viald boot .*$HOME/.vial/data.img" | head -1)
  /usr/bin/footprint -p "$pid" | awk '/Footprint:/ { for (n = 1; n < NF; n++) if ($n == "Footprint:") { print int($(n + 2) == "GB" ? $(n + 1) * 1024 : $(n + 1)); exit } }'
}

# Starts containers all the time, which have to say the right thing.
containers() {
  local end=$((SECONDS + seconds)) count=0 wrong=0 expected got
  expected=$(d run --rm "$image" md5sum /bin/busybox)
  while [ $SECONDS -lt $end ]; do
    got=$(d run --rm "$image" md5sum /bin/busybox 2>&1)
    [ "$got" = "$expected" ] || { wrong=$((wrong + 1)); echo "WRONG: $got"; }
    count=$((count + 1))
  done
  echo "$wrong wrong of $count containers"
  [ -n "$expected" ] && [ $wrong = 0 ]
}

# Has a program sleep and wake up all the time, sometimes while its memory is on the way to the disk.
naps() {
  local program count=0 most=0 now
  d run --rm --name naps -v "$HOME/tools:/t:ro" "$image" /t/memory 2 200 "$seconds" >"$out/nap" 2>&1 & program=$!
  sleep 2
  while kill -0 $program 2>/dev/null; do
    "$vial" sleep naps >/dev/null 2>&1 && count=$((count + 1))
    sleep 5.$((RANDOM % 4))
    now=$(root 'tail -n +2 /proc/swaps | tr -s "\t " " " | cut -d " " -f 4')
    [ "${now:-0}" -le $most ] || most=$now
    "$vial" wake naps >/dev/null 2>&1
    sleep 0.$((RANDOM % 9))
  done
  cat "$out/nap"
  wait $program || return 1
  echo "$(tail -1 "$out/nap"), after it slept $count times with up to $((most / 1024)) MB on the disk"
  [ $most -gt 0 ]
}

# Has programs here and in containers use the same files at once.
sharing() {
  local at=/Volumes/vial-stress-test/both half=$((seconds / 2)) bad=0 ways turns lines longest counts
  rm -rf "$at" && mkdir -p "$at"
  share() { d run --rm -u "$1" -v "$HOME/tools:/t:ro" -v "$at:/w" "$image" /t/both "${@:2}"; }
  share 1000:1000 ways /w/ways "$seconds" >"$out/ways" 2>&1 & ways=$!
  share 0 turns /w/turns linux "$half" >"$out/turns" 2>&1 & turns=$!
  "$HOME/tools/share" turns "$at/turns" mac "$half" || bad=1
  wait $turns || bad=1
  for longest in 100 9000 100000; do
    share 0 lines /w/lines c $((half / 4)) $longest >"$out/lines" 2>&1 & lines=$!
    until [ -s "$at/lines" ] || ! kill -0 $lines 2>/dev/null; do sleep 0.01; done
    counts=$("$HOME/tools/share" lines "$at/lines" m $((half / 4)) $longest) && wait $lines && counts="$counts $(cat "$out/lines")" || { bad=1; echo "$counts"; cat "$out/lines"; }
    # Without quotes, they are names and numbers.
    "$HOME/tools/share" check "$at/lines" $counts || bad=1
    rm -f "$at/lines"
  done
  wait $ways || bad=1
  cat "$out/turns" "$out/ways"
  cmp "$at/ways" "$at/ways.expected" || bad=1
  rm -rf "$at"
  [ $bad = 0 ]
}

# Compiles the programs that this needs, unless that's done.
compile() {
  if [ ! -x "$HOME/tools/share" ] || [ -n "$(find tests/stress -name '*.c' -newer "$HOME/tools/share")" ]; then
    d run --rm -v "$PWD/tests/stress:/in:ro" -v "$HOME/tools:/out" "$image" \
      sh -c 'apk add -q gcc musl-dev linux-headers && for p in memory files streams bursts answers clock both late; do gcc -O2 -static -pthread -o /out/$p /in/$p.c || exit 1; done' || { say FAILED "compiling"; exit 1; }
    cc -O2 -o "$HOME/tools/check" tests/stress/files.c && cc -O2 -o "$HOME/tools/talk" tests/stress/streams.c && cc -O2 -o "$HOME/tools/questions" tests/stress/answers.c && cc -O2 -o "$HOME/tools/share" tests/stress/both.c || { say FAILED "compiling for the Mac"; exit 1; }
  fi
}

machine() {
  echo "a machine with $1 MB"
  local out="$HOME/out" shared=/Volumes/vial-stress-test/shared part high=0 now pids=() n before
  local names=(memory disk folder ssd ports calls network bursts questions requests containers naps clock sharing) answers replies denied
  rm -rf "$out" "$HOME/shared" "$shared"
  mkdir -p "$out" "$HOME/shared" "$shared"
  "$vial" stop >/dev/null 2>&1
  "$vial" start --memory "$1" >/dev/null || { say FAILED "start with $1 MB"; return; }
  compile
  if part=$(d run --rm -v "$HOME/tools:/t:ro" "$image" /t/memory 16 "$3" 3 2>&1); then say ok "$3 MB at once, right after the start"; else say FAILED "$3 MB at once: $part"; fi
  if part=$(d run --rm --cap-add NET_ADMIN -v "$HOME/tools:/t:ro" "$image" /t/bursts 3 500 2>&1); then say ok "small pieces, while nothing else runs: $part"; else say FAILED "small pieces, while nothing else runs: $part"; fi
  d run -d --rm --name replies -p "127.0.0.1:$((port + 2)):80" -v "$HOME/tools:/t:ro" "$image" /t/answers serve 80 >/dev/null
  "$HOME/tools/questions" serve $((port + 3)) >"$out/replies" 2>&1 & replies=$!
  for _ in $(seq 100); do
    ! grep -q ready "$out/replies" || break
    sleep 0.1
  done
  if part=$("$HOME/tools/questions" ask 127.0.0.1 $((port + 2)) 1 3 "$(patience)" 2>&1); then say ok "questions of the Mac, while nothing else runs: $part"; else say FAILED "questions of the Mac, while nothing else runs: $part"; fi
  if part=$(d run --rm -v "$HOME/tools:/t:ro" "$image" /t/answers ask host.docker.internal $((port + 3)) 1 3 "$(patience)" 2>&1); then say ok "questions of a container, while nothing else runs: $part"; else say FAILED "questions of a container, while nothing else runs: $part"; fi
  # It should look for memory to give back much more often than it usually does.
  root 'echo 1 >/sys/module/more_memory/parameters/look_every' || say FAILED "the VM can't take and give memory"
  d volume rm -f stress >/dev/null 2>&1
  d network create stress >/dev/null
  d run -d --rm --name answers --network stress -p "127.0.0.1:$port:80" -v "$HOME/tools:/t:ro" "$image" /t/streams serve 80 >/dev/null
  "$HOME/tools/talk" serve $((port + 1)) >"$out/answers" 2>&1 & answers=$!
  for _ in $(seq 100); do
    ! grep -q ready "$out/answers" || break
    sleep 0.1
  done
  d run --rm -v "$HOME/tools:/t:ro" "$image" /t/memory 12 "$2" "$seconds" >"$out/memory" 2>&1 & pids+=($!)
  d run --rm -v "$HOME/tools:/t:ro" -v stress:/data "$image" /t/files write /data 4 "$seconds" >"$out/disk" 2>&1 & pids+=($!)
  d run --rm -v "$HOME/tools:/t:ro" -v "$shared:/data" "$image" /t/files write /data 3 "$seconds" >"$out/folder" 2>&1 & pids+=($!)
  # A folder on the SSD goes another way through macOS. This much is enough to see that it works.
  d run --rm -v "$HOME/tools:/t:ro" -v "$HOME/shared:/data" "$image" /t/files write /data 1 "$seconds" 500 >"$out/ssd" 2>&1 & pids+=($!)
  before=$(copied) denied=$(refused)
  "$HOME/tools/talk" ask 127.0.0.1 "$port" 12 "$seconds" >"$out/ports" 2>&1 & pids+=($!)
  d run --rm -v "$HOME/tools:/t:ro" "$image" /t/streams ask host.docker.internal $((port + 1)) 12 "$seconds" >"$out/calls" 2>&1 & pids+=($!)
  d run --rm --network stress -v "$HOME/tools:/t:ro" "$image" /t/streams ask answers 80 12 "$seconds" >"$out/network" 2>&1 & pids+=($!)
  d run --rm --cap-add NET_ADMIN -v "$HOME/tools:/t:ro" "$image" /t/bursts "$seconds" >"$out/bursts" 2>&1 & pids+=($!)
  "$HOME/tools/questions" ask 127.0.0.1 $((port + 2)) 2 "$seconds" >"$out/questions" 2>&1 & pids+=($!)
  d run --rm -v "$HOME/tools:/t:ro" "$image" /t/answers ask host.docker.internal $((port + 3)) 2 "$seconds" >"$out/requests" 2>&1 & pids+=($!)
  containers >"$out/containers" 2>&1 & pids+=($!)
  naps >"$out/naps" 2>&1 & pids+=($!)
  d run --rm -v "$HOME/tools:/t:ro" "$image" /t/clock 4 "$seconds" >"$out/clock" 2>&1 & pids+=($!)
  sharing >"$out/sharing" 2>&1 & pids+=($!)
  while kill -0 "${pids[0]}" 2>/dev/null; do
    now=$(used)
    [ "${now:-0}" -le $high ] || high=$now
    sleep 1
  done
  for n in "${!names[@]}"; do
    part=${names[n]}
    if wait "${pids[n]}"; then say ok "$part: $(tail -1 "$out/$part")"; else say FAILED "$part"; tail -25 "$out/$part"; fi
  done
  denied=$(($(refused) - denied))
  [ $denied = 0 ] || echo "macOS had no memory for $denied packets meanwhile"
  # About half of it goes to the Mac, and there's no need to copy most of that.
  part=$(tail -qn 1 "$out/ports" "$out/calls" | awk '{ for (n = 2; n <= NF; n++) if ($n == "GB") all += $(n - 1) } END { print int(all * 1000) }')
  now=$(($(copied) - before))
  if [ "$part" -gt 0 ] && [ $now -lt $((part * 8 / 10)) ]; then say ok "the VM copied $now of $part MB between containers and the Mac"; else say FAILED "the VM copied $now of $part MB between containers and the Mac"; fi
  kill $answers $replies; wait $answers $replies 2>/dev/null
  d stop -t 0 answers replies >/dev/null
  d network rm stress >/dev/null
  for n in "$shared" "$HOME/shared"; do
    if part=$("$HOME/tools/check" check "$n"); then say ok "the Mac sees the same files: $part"; else say FAILED "the files on the Mac: $part"; fi
  done
  # Half of the files go. The Mac gets their space back, and nothing happens to the others, which come from the
  # disk again after Linux forgot all of it.
  before=$(du -m "$HOME/.vial/data.img" | cut -f1)
  part=$(d run --rm -v stress:/data "$image" sh -c 'cd /data; du -cm *-0 *-2 | tail -1 | cut -f1; rm *-0 *-2 *-0.key *-2.key; sync')
  for _ in $(seq 15); do
    now=$(du -m "$HOME/.vial/data.img" | cut -f1)
    [ $((before - now)) -lt $((part * 3 / 4)) ] || break
    sleep 1
  done
  if [ "$part" -gt 0 ] && [ $((before - now)) -ge $((part * 3 / 4)) ]; then say ok "the Mac has its disk back: $((before - now)) MB, after deleting $part MB"; else say FAILED "the Mac has $((before - now)) MB of its disk back, after deleting $part MB"; fi
  if part=$(root 'echo 3 >/proc/sys/vm/drop_caches' && d run --rm -v "$HOME/tools:/t:ro" -v stress:/data "$image" /t/files check /data); then
    say ok "the rest of the disk, after emptying the cache: $part"
  else say FAILED "the rest of the disk, after emptying the cache: $part"; fi
  part=$(root 'dmesg | grep -iE -A 30 "out of memory|oom|allocation failure|BUG|WARNING|corrupt|I/O error|EXT4-fs error"')
  if [ -z "$part" ]; then say ok "Linux has no complaints"; else say FAILED "Linux complains:"; echo "$part" | head -40; fi
  d volume rm stress >/dev/null
  root 'echo 1 >/proc/sys/vm/compact_memory'
  for _ in $(seq 40); do
    now=$(used)
    [ "$now" -ge $((high / 5)) ] || break
    sleep 1
  done
  if [ "$now" -lt $((high / 5)) ]; then say ok "the Mac has its memory back: $now MB in use, after $high MB"; else say FAILED "the VM still uses $now MB, after $high MB"; fi
}

# Has the VM work while the Mac has more to do than it has CPUs. macOS then pauses the VM's CPUs all the time, also
# one that has a lock, or that is the next to get one.
busy_mac() {
  echo "a busy Mac"
  local out="$HOME/out" part n seconds=20 names=(memory calls network containers late) pids=() others=() answers
  rm -rf "$out" && mkdir -p "$out"
  "$vial" stop >/dev/null 2>&1
  "$vial" start --memory 3072 >/dev/null || { say FAILED "start"; return; }
  compile
  d network create stress >/dev/null
  d run -d --rm --name answers --network stress -v "$HOME/tools:/t:ro" "$image" /t/streams serve 80 >/dev/null
  "$HOME/tools/talk" serve $((port + 1)) >"$out/answers" 2>&1 & answers=$!
  # Nothing in the VM may have to wait for more than a second. It's about 0.1.
  d run --rm -v "$HOME/tools:/t:ro" "$image" /t/late $((seconds + 5)) 1000 >"$out/late" 2>&1 & part=$!
  sleep 1
  d run --rm -v "$HOME/tools:/t:ro" "$image" /t/memory 12 2200 "$seconds" >"$out/memory" 2>&1 & pids+=($!)
  d run --rm -v "$HOME/tools:/t:ro" "$image" /t/streams ask host.docker.internal $((port + 1)) 12 "$seconds" >"$out/calls" 2>&1 & pids+=($!)
  d run --rm --network stress -v "$HOME/tools:/t:ro" "$image" /t/streams ask answers 80 12 "$seconds" >"$out/network" 2>&1 & pids+=($!)
  containers >"$out/containers" 2>&1 & pids+=($!)
  pids+=($part)
  sleep 2
  for n in $(seq "$(sysctl -n hw.ncpu)"); do
    while :; do :; done & others+=($!)
  done
  sleep $((seconds - 4))
  kill "${others[@]}"; wait "${others[@]}" 2>/dev/null
  for n in "${!names[@]}"; do
    part=${names[n]}
    if wait "${pids[n]}"; then say ok "$part: $(tail -1 "$out/$part")"; else say FAILED "$part"; tail -25 "$out/$part"; fi
  done
  kill $answers; wait $answers 2>/dev/null
  d stop -t 0 answers >/dev/null
  d network rm stress >/dev/null
}

# Ends a machine that takes far too long, because then something in it hangs. Whatever waits for it fails.
watch() {
  sleep $((seconds * 4 + 300)) &
  local nap=$!
  trap 'kill $nap; exit' TERM
  wait $nap
  echo "FAILED: the VM hangs"
  pkill -f "viald boot .*$HOME/.vial/data.img"
}

for m in "$@"; do
  watch & guard=$!
  if [ "$m" = busy ]; then busy_mac; else machine ${m//:/ }; fi
  kill $guard 2>/dev/null; wait $guard 2>/dev/null
  guard=
done
[ -z "$failed" ]
