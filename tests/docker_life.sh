# Checks of what happens around containers for docker.sh, which has the functions they use: events,
# health checks, what they share with each other, and their rights. Docker gives the same answers.

health() {
  d run -d --name h-app --label h=1 --health-cmd 'cat /ok' --health-interval 200ms --health-retries 2 $image sleep 1000 >/dev/null
  is "a container that isn't healthy" "$(until_is unhealthy d inspect h-app --format '{{.State.Health.Status}}'; d ps --filter health=unhealthy --filter label=h=1 --format '{{.Names}}'; d inspect h-app --format '{{with index .State.Health.Log 0}}{{.ExitCode}} {{.Output}}{{end}}')" "unhealthy
h-app
1 cat: can't open '/ok': No such file or directory"
  d exec h-app sh -c 'echo fine > /ok'
  is "one that is again" "$(until_is healthy d inspect h-app --format '{{.State.Health.Status}} {{.State.Health.FailingStreak}}' >/dev/null; d inspect h-app --format '{{.State.Health.Status}} {{.State.Health.FailingStreak}}')" "healthy 0"
  has "docker ps shows it" "$(d ps --filter name=h-app --format '{{.Status}}')" "(healthy)"
  d rm -f h-app >/dev/null
}

happenings() {
  local heard=$HOME/events
  # Docker only keeps the last 256 events, and the other checks make more than that.
  d events --filter label=ev=1 --format '{{.Type}} {{.Action}} {{.Actor.Attributes.name}} {{.Actor.Attributes.exitCode}}' >"$heard" 2>/dev/null &
  local listener=$!
  until_is ev-x sh -c "docker --context vial run --rm --name ev-x --label ev=1 $image true; grep -o -m 1 ev-x '$heard'" >/dev/null
  d run --name ev-app --label ev=1 $image sh -c 'exit 3'
  d rename ev-app ev-b; d rm ev-b >/dev/null
  is "docker events" "$(until_is "container destroy ev-b" tail -1 "$heard" >/dev/null; grep -v ev-x "$heard" | sed 's/<no value>//; s/ *$//')" "container create ev-app
container attach ev-app
container start ev-app
container die ev-app 3
container rename ev-b
container destroy ev-b"
  kill $listener
}

sharing() {
  d run -d --rm --name l-again $image sh -c 'echo x >>/file; sleep 1000' >/dev/null
  is "restarting one with --rm" "$(d restart -t 0 l-again; until_is 2 sh -c 'docker --context vial exec l-again cat /file | wc -l | tr -d " "'; d rm -f l-again; d ps -a --format '{{.Names}}' | grep l-again)" "l-again
2
l-again"
  is "docker run --init" "$(d run --rm --init $image sh -c 'cat /proc/1/comm; (sleep 0.01 & exec true); sleep 0.1; ps -o stat | grep -c Z')" "docker-init
0"
  is "it passes on the exit status" "$(status d run --rm --init $image sh -c 'exit 7') $(status d run --rm --init $image nothing-here)" "7 127"
  is "it passes on signals" "$(d run -d --name s-init --init $image sh -c 'trap "echo bye; exit 3" TERM; echo hi; while :; do sleep 0.05; done' >/dev/null; until_is hi d logs s-init >/dev/null; d stop s-init >/dev/null; d logs s-init; d inspect s-init --format '{{.State.ExitCode}}'; d rm s-init)" "hi
bye
3
s-init"
  d run -d --name s-one --ipc shareable -h s-one $image sh -c 'echo hi > /dev/shm/x; exec sleep 1000' >/dev/null
  is "the processes and memory of another container" "$(d run --rm --pid container:s-one --ipc container:s-one $image sh -c 'cat /proc/1/comm /dev/shm/x')" "sleep
hi"
  has "memory that isn't shared" "$(d run -d --name s-two $image sleep 1000 >/dev/null; d run --rm --ipc container:s-two $image true 2>&1; d rm -f s-two)" "non-shareable IPC"
  is "the processes of the VM" "$(d run --rm --pid host $image cat /proc/1/comm)" "init"
  is "the name of the VM" "$(d run --rm --uts host $image hostname)" vial
  d rm -f s-one >/dev/null
  is "docker run --privileged" "$(d run --rm --privileged $image sh -c 'grep CapEff /proc/self/status | cut -f 2; mkdir /m; mount -t tmpfs none /m && echo mounts; test -b /dev/vda && echo devices; mkdir /sys/fs/cgroup/a && echo groups')" "000001ffffffffff
mounts
devices
groups"
  is "docker exec --privileged" "$(d run -d --name s-exec $image sleep 1000 >/dev/null; for p in false true; do d exec --privileged=$p s-exec grep CapEff /proc/self/status | cut -f 2; done; d rm -f s-exec)" "00000000a80425fb
000001ffffffffff
s-exec"
  # Systems that manage groups themselves do this. Linux allows no processes next to groups that share.
  d run -d --privileged --name s-groups $image sh -c 'cd /sys/fs/cgroup; mkdir own; echo 1 >own/cgroup.procs; echo +memory >cgroup.subtree_control; touch /ready; exec sleep 1000' >/dev/null
  is "docker exec where the groups are divided" "$(until_is "" d exec s-groups cat /ready; d exec s-groups sh -c 'cat /sys/fs/cgroup/cgroup.subtree_control; grep -c own /proc/self/cgroup'; d rm -f s-groups)" "memory
1
s-groups"
}
