#!/bin/bash
# Installs Vial into a new home folder and uses it with the real `docker` command, the way people do.
# Downloads a few small images, and BuildKit. Everything it makes is in build/test-home, and the VM's disk is in
# memory.
set -u
cd "$(dirname "$0")/.." || exit 1
# These are big downloads, so ones that are here already will do.
plugins="$HOME/.docker/cli-plugins"
export HOME="$PWD/build/test-home"
unset DOCKER_HOST DOCKER_CONFIG DOCKER_CONTEXT VIAL_HOME
# Ports 80 and 443 may belong to someone else.
export VIAL_DOMAINS="18080 18443"
vial="$PWD/build/app/bin/vial"
image=alpine:3.20
failed=$(mktemp)

# Something from an earlier run may still be there.
"$vial" stop >/dev/null 2>&1
rm -rf "$HOME"
. tests/memory_disk.sh
trap '"$vial" stop >/dev/null 2>&1; remove_memory_disk vial-docker-test; remove_memory_disk vial-docker-saving; remove_memory_disk VIALTEST; rm -f "$failed"' EXIT
make_memory_disk vial-docker-test 8192
mkdir -p "$HOME" && ln -s /Volumes/vial-docker-test "$HOME/.vial"

say() { echo "$1: $2"; [ "$1" = ok ] || echo "$2" >>"$failed"; }
is() { if [ "$2" = "$3" ]; then say ok "$1"; else say FAILED "$1"; diff <(echo "$3") <(echo "$2") | sed 's/^/    /'; fi; }
has() { case "$2" in *"$3"*) say ok "$1" ;; *) say FAILED "$1"; echo "$2" | sed 's/^/    /' ;; esac; }
# Runs `docker`, and kills it if it takes longer than anything here should.
d() {
  limit="${limit:-30}" perl -e '$p = fork; exec @ARGV if !$p; $SIG{ALRM} = sub { kill 9, $p }; alarm $ENV{limit}; waitpid $p, 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' \
    docker --context "${context:-vial}" "$@"
}
run() { d run --rm "$image" "$@"; }
status() { "$@" >/dev/null 2>&1; echo $?; }
# Waits up to 5 seconds for a command to print something.
until_is() { for _ in $(seq 100); do [ "$("${@:2}" 2>/dev/null)" = "$1" ] && break; sleep 0.05; done; "${@:2}"; }

setup() {
  is "status before the first start" "$("$vial" status; echo $?)" "Vial isn't running. Start it with: vial start
3"
  # Without the plugins, `vial start` downloads them, and that's 110 MB.
  mkdir -p "$HOME/.docker/cli-plugins"
  for name in docker-compose docker-buildx; do
    if [ -x "$plugins/$name" ]; then ln -s "$plugins/$name" "$HOME/.docker/cli-plugins/$name"; fi
  done
  local got; got=$("$vial" start) || { echo "$got"; exit 1; }
  # Let Vial provide any missing plugins. Never report success with part of the suite disabled.
  d compose version && d buildx version || { say FAILED "Compose and Buildx are required"; exit 1; }
  has "vial start" "$got" "To use it: docker context use vial"
  has "starting it again does nothing" "$("$vial" start)" "Vial is already running."
  has "vial status" "$("$vial" status)" "0 running, 0 stopped"
  has "docker run hello-world" "$(d run --rm hello-world 2>&1)" "Hello from Docker!"
  is "docker pull" "$(d pull -q $image)" "docker.io/library/$image"
  has "pulling it again" "$(d pull $image)" "Image is up to date for $image"
}

output() {
  is "both streams" "$(run sh -c 'echo out; echo err >&2' 2>/dev/null)$(run sh -c 'echo out; echo err >&2' 2>&1 >/dev/null)" "outerr"
  is "input" "$(echo hello | d run -i --rm $image cat)" "hello"
  is "a lot of input and output" "$(head -c 3000000 /dev/zero | d run -i --rm $image cat | wc -c | tr -d ' ')" 3000000
  is "someone who reads slowly" "$(run head -c 50000000 /dev/zero | (sleep 1; wc -c | tr -d ' '))" 50000000
  is "how it ended" "$(status run sh -c 'exit 7') $(status run sh -c 'sleep 9 & kill -9 $!; wait $!') $(status run nothing-here) $(status run /etc/passwd)" "7 137 127 126"
  has "a missing program" "$(run nothing-here 2>&1)" '"nothing-here": executable file not found in $PATH'
}

terminal() {
  # What a program writes last can get lost when its terminal closes: macOS drops what nobody has read yet. So a shell
  # keeps it open for a moment, as the one in a window would.
  local got; got=$(expect -c '
    set timeout 10
    set stty_init "rows 30 columns 100"
    spawn -noecho docker --context vial run -it --name term '$image' sh
    expect "# "; send "stty size; tty; echo \$TERM\r"
    expect "# "; send "sleep 50\r"; sleep 0.5; send "\003"
    expect "# "; send "echo still here\r"
    expect "# "; send "\020\021"; expect eof
    spawn -noecho sh -c {docker --context vial exec -it term sh -c "test -t 1 && tty"; sleep 0.3}; expect eof
    spawn -noecho docker --context vial attach term
    sleep 0.5; send "exit 9\r"; expect eof
    catch wait result; puts "ended with [lindex $result 3]"' | tr -d '\r')
  has "a terminal has the size of ours" "$got" "30 100"
  is "a terminal has its size from the start" "$(for _ in $(seq 10); do expect -c 'set stty_init "rows 30 columns 100"; log_user 0
    spawn -noecho docker --context vial run -it --rm '$image' stty size
    expect -re {[0-9]+ [0-9]+} { puts $expect_out(0,string) }; catch {expect eof}'; done | sort -u)" "30 100"
  has "a terminal has a name" "$got" "/dev/pts/0"
  has "control-C ends a program, but not the shell" "$got" "still here"
  has "another terminal in the same container" "$got" "/dev/pts/1"
  has "leaving a container and coming back" "$got" "ended with 9"
  # Who offers a terminal and who says which process that is are two processes, and either can be first.
  d run -d --name many $image sleep 1000 >/dev/null
  is "a terminal every time" "$(for _ in 1 2 3 4 5 6 7 8; do for _ in $(seq 25); do d exec -t many sh -c 'tty | cut -c-9'; done & done | tr -d '\r' | sort | uniq -c | tr -s ' ')" " 200 /dev/pts/"
  d rm -f term many >/dev/null
}

life() {
  d run -d --name life $image sh -c 'echo one; echo two >&2; trap "echo bye; exit 5" TERM; while :; do sleep 0.05; done' >/dev/null
  is "docker logs" "$(until_is "one
two" d logs life 2>&1)" "one
two"
  is "docker logs --tail" "$(d logs --tail 1 life 2>&1)" "two"
  is "docker ps" "$(d ps --filter name=life --format '{{.Names}} {{.Image}} {{.State}}')" "life $image running"
  is "docker exec" "$(d exec -e A=b -w /tmp -u nobody life sh -c 'echo $A; pwd; id -un'; echo $?)" "b
/tmp
nobody
0"
  is "docker exec -i" "$(echo piped | d exec -i life cat)" "piped"
  is "docker exec passes on the exit status" "$(status d exec life sh -c 'exit 3') $(status d exec life nothing-here)" "3 127"
  has "docker top" "$(d top life)" "sleep 0.05"
  d pause life >/dev/null
  is "docker pause" "$(d ps --filter name=life --format '{{.State}}') $(status d exec life true)" "paused 1"
  d unpause life >/dev/null
  has "removing one that runs" "$(d rm life 2>&1)" "container is running"
  is "docker stop" "$(d stop life; d inspect life --format '{{.State.Status}} {{.State.ExitCode}}')" "life
exited 5"
  is "docker start, restart and kill" "$(d start life; d restart -t 0 life; d kill life; d inspect life --format '{{.State.ExitCode}}')" "life
life
life
137"
  d rename life after
  is "the log has every run" "$(d logs after 2>/dev/null | grep -c one)" 3
  is "docker rm" "$(d rm after; d ps -aq --filter name=after)" "after"
  has "one that's gone" "$(d inspect after 2>&1)" "o such object: after"
}

settings() {
  is "environment, folder, user and name" "$(d run --rm -e A=b -w /usr -h box -u 1000:1000 $image sh -c 'echo $A $(pwd) $(hostname) $(id -u):$(id -g) $(cat /etc/hostname)')" "b /usr box 1000:1000 box"
  is "limits" "$(d run --rm -m 64m --cpus 1.5 --pids-limit 99 $image sh -c 'cd /sys/fs/cgroup; echo $(cat memory.max cpu.max pids.max)')" "67108864 150000 100000 99"
  is "a root directory that can't change" "$(d run --rm --read-only --tmpfs /t $image sh -c 'touch /x 2>/dev/null || touch /t/x && echo only /t')" "only /t"
  is "rights" "$(d run --rm --cap-drop ALL --cap-add NET_RAW $image grep CapEff /proc/self/status | cut -f 2)" 0000000000002000
  is "another program" "$(d run --rm --entrypoint echo $image one two)" "one two"
  is "using too much memory" "$(d run --name big -m 20m $image sh -c 'x=a; while :; do x=$x$x; done' 2>/dev/null; echo $?; d inspect big --format '{{.State.OOMKilled}}'; d rm big)" "137
true
big"
  d run -d --name again --restart on-failure:2 $image sh -c 'echo try; exit 1' >/dev/null
  is "docker run --restart" "$(until_is 2 d inspect again --format '{{.RestartCount}}'; sleep 0.3; d logs again; d rm again)" "2
try
try
try
again"
  has "what can't work is refused" "$(d run --rm --tmpfs no-slash $image true 2>&1)" "'no-slash' mount path must be absolute"
  has "what we can't do yet is refused" "$(d run --rm --device-read-bps /dev/null:1mb $image true 2>&1)" "Vial doesn't support --device-read-bps yet"
}

images() {
  is "docker tag and rmi" "$(d tag $image mine:1; d images mine --format '{{.Repository}}:{{.Tag}}'; d run --rm mine:1 echo works; d rmi mine:1)" "mine:1
works
Untagged: mine:1"
  # Others give more names to $image meanwhile, and then one of them can go.
  has "removing one that's in use" "$(d create --name user $image >/dev/null; d commit user used >/dev/null; d rm user >/dev/null; d create --name user used >/dev/null; d rmi used 2>&1; d rm user; d rmi used >/dev/null)" "is using its referenced image"
  has "docker image inspect" "$(d image inspect $image)" '"Architecture": "arm64"'
  has "an image that doesn't exist" "$(d pull vial-no-such-image 2>&1)" "pull access denied"
}

crowd() {
  is "40 at once" "$(for n in $(seq 40); do run echo $n & done | sort -n | tr '\n' ' '; wait)" "$(seq 40 | tr '\n' ' ')"
}

. tests/test_vm.sh

# What's left when everything stops, or is cut off.
restarts() {
  # The first program of a container ignores requests to end, unless it knows about them.
  d run -d --name keeps --restart always --stop-timeout 3 $image sleep 1000 >/dev/null
  d run -d --name ends $image sh -c 'trap exit TERM; while :; do sleep 0.05; done' >/dev/null
  d run -d --name rests --restart always $image sh -c 'trap "echo bye; exit" TERM; while :; do sleep 0.05; done' >/dev/null
  "$vial" sleep rests >/dev/null; sleep 6
  is "vial stop" "$("$vial" stop; "$vial" status)" "Waiting for keeps to stop. To end one now: docker kill NAME
Vial stopped.
Vial isn't running. Start it with: vial start"
  "$vial" start >/dev/null
  is "after a restart" "$(until_is "rests
keeps" d ps --format '{{.Names}}'; d inspect ends --format '{{.State.Status}}'; rest_of rests; d logs rests)" "rests
keeps
exited
running
bye"
  "$vial" sleep rests >/dev/null
  # Two with --rm: one that runs, and one that was about to when it was cut off, so Vial has no note that it started.
  d run -d --rm --name goes $image sleep 1000 >/dev/null
  d create --rm --name early $image sleep 1000 >/dev/null; d create --rm --name later $image echo later >/dev/null
  d run --rm --privileged --pid host $image sh -c "mkdir -p /proc/1/root/data/containers/$(d inspect early --format '{{.Id}}')/work/work/incompat/volatile; sync"
  kill -9 "$(test_vm_pid)" || { say FAILED "stopping the test VM"; return; }
  sleep 0.3
  "$vial" start >/dev/null
  is "after a crash" "$(until_is "rests
keeps" d ps --format '{{.Names}}'; rest_of rests; run echo fine)" "rests
keeps
running
fine"
  is "what --rm deletes after a crash" "$(d ps -a --format '{{.Names}}' | grep -E 'goes|early|later'; d start -a later; d ps -a --format '{{.Names}}' | grep later)" "later
later"
  d rm -f keeps ends rests >/dev/null
}

. tests/docker_network.sh
. tests/docker_volumes.sh
. tests/docker_files.sh
. tests/docker_copy.sh
. tests/docker_life.sh
. tests/docker_images.sh
. tests/docker_compose.sh
. tests/docker_build.sh
. tests/docker_intel.sh
. tests/docker_sleep.sh
. tests/docker_ui.sh
. tests/docker_domains.sh
. tests/docker_machines.sh
. tests/docker_graphics.sh
. tests/docker_mcp.sh

# When some of the Mac's DNS servers don't answer, macOS can take 6 seconds for a name, and programs in Alpine only wait
# for 5. So the Mac keeps knowing the names that the tests ask for.
look_up() { for n in dl-cdn.alpinelinux.org registry-1.docker.io auth.docker.io production.cloudflare.docker.com example.com one.one.one.one; do dscacheutil -q host -a name $n; done >/dev/null 2>&1; }
look_up
(while kill -0 $$ 2>/dev/null; do look_up; sleep 3; done &)

setup
# These have nothing to do with each other.
parts=(${PARTS:-output terminal life settings images crowd networks ports names volumes filling nameless mounts folders content deleting syncing right_away usb_stick events copying health happenings sharing committing limits saving pushing composing building intel versions sleeping storing napping sharers interface domains machines graphics agents})
jobs=()
for part in "${parts[@]}"; do
  "$part" &
  jobs+=("$!")
done
for index in "${!jobs[@]}"; do
  wait "${jobs[$index]}" || say FAILED "${parts[$index]} exited early"
done
is "nothing is left behind" "$(d ps -a --format '{{.Names}} {{.Image}} {{.Status}}'; d volume ls -q)" ""
restarts
machines_again

[ -s "$failed" ] && { echo "$(wc -l <"$failed" | tr -d ' ') failed"; exit 1; }
echo done
