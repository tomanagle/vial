#!/bin/sh
# The first process of the test machine. Runs containers with our runtime, compares some with runc,
# and tries to break out of others. Prints a line for each check, and `done` if none failed.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
mount -t proc proc /proc && mount -t sysfs sys /sys && mount -t cgroup2 cgroup /sys/fs/cgroup &&
  mount -o bind /tests /tests && mount -o remount,bind,ro /tests && mkdir -p /run /work /outside && mount -t tmpfs run /run && mount -t tmpfs work /work || {
  echo "setup failed"
  poweroff -f
}
dmesg -n 1
failed=0
cd /work && runc spec && jq --slurpfile list /docker-seccomp.json -f /tests/docker.jq config.json >base.json || failed=1

# config CHANGE [ARGUMENT...]: writes config.json with a change to Docker's defaults, as a jq
# expression. The arguments are the program to run.
config() {
  change=$1
  shift
  jq --args "(.process.args = \$ARGS.positional) | $change" -- "$@" <base.json >config.json || failed=1
}
run() { /tests/runtime run test </dev/null 2>&1; }
# container CHANGE SCRIPT: runs a shell script in a container.
container() {
  config "$1" sh -c "$2"
  run
}
# is NAME GOT WANTED
is() {
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    failed=1
    printf 'FAILED: %s\n--- got\n%s\n--- wanted\n%s\n' "$1" "$2" "$3"
  fi
}
# says NAME GOT WANTED: the same for a part of what it says.
says() {
  case "$2" in *"$3"*) echo "ok: $1" ;; *) is "$1" "$2" "$3" ;; esac
}
# same NAME CHANGE SCRIPT: the container finds the same as it would with runc.
same() {
  # runc copies the two streams separately, so their order would vary.
  config "$2" sh -c "exec 2>&1; $3; echo finished"
  ours=$(run; echo "status $?")
  theirs=$(runc run test </dev/null 2>&1; echo "status $?")
  case "$ours" in *finished*) ;; *) theirs="something that finishes" ;; esac
  is "$1, like runc" "$ours" "$theirs"
}

# A shell
config . sh
is "a shell reads commands" "$(printf 'cd /etc\necho $((6 * 7)) $(hostname) $PWD\n' | /tests/runtime run test)" "42 runc /etc"
same "the process" . 'id; pwd; env; grep -E "^(Cap|NoNew|Seccomp:|SigBlk|Groups|Umask|Threads)" /proc/self/status; ulimit -a; cat /proc/self/oom_score_adj'
is "no signals are ignored" "$(container . 'grep SigIgn /proc/self/status')" "SigIgn:	0000000000000000"
same "the devices" . 'ls -l /dev /dev/pts /dev/shm | sed "s/ [A-Z][a-z][a-z] .*:[0-9]* / /"; head -c 3 /dev/zero | wc -c; tty'
same "the mounts" 'del(.linux.maskedPaths)' 'cat /proc/self/mounts | sed "s/,inode64//"'
same "the files" . 'ls -l /proc/self/fd | wc -l; ls /; ls /sys/fs/cgroup | head -3; stat -c "%a %U" / /dev /proc /sys /dev/shm'
same "another user" '.process.user = {uid: 1000, gid: 1001, additionalGids: [5, 6], umask: 63} | .process.cwd = "/var"' 'id; pwd; umask; grep Cap /proc/self/status; touch /etc/x'
same "ambient rights" '.process.user.uid = 1000 | .process.capabilities.ambient = ["CAP_CHOWN"] | .process.capabilities.inheritable = ["CAP_CHOWN"]' 'grep Cap /proc/self/status'
same "no new rights" '.process.noNewPrivileges = true' 'grep -E "^(NoNew|Seccomp|Cap)" /proc/self/status'
same "limits on the process" '.process.rlimits = [{type: "RLIMIT_NOFILE", soft: 77, hard: 99}] | .process.oomScoreAdj = 321' 'ulimit -n; ulimit -Hn; cat /proc/self/oom_score_adj'

# Namespaces
for n in pid net ipc uts mnt cgroup; do
  got=$(container . "readlink /proc/self/ns/$n")
  [ -n "$got" ] && [ "$got" != "$(readlink /proc/self/ns/$n)" ] || is "its own $n namespace" "$got" "another one"
done
is "only sees its own processes" "$(container . 'echo /proc/[0-9]*')" "/proc/1"
is "only sees its own control group" "$(container . 'cat /proc/self/cgroup')" "0::/"
is "changes its own host name only" "$(container '.process.capabilities.bounding += ["CAP_SYS_ADMIN"] | .process.capabilities.effective += ["CAP_SYS_ADMIN"] | .process.capabilities.permitted += ["CAP_SYS_ADMIN"] | del(.linux.seccomp)' 'hostname changed; hostname')$(hostname)" "changed(none)"
is "has a loopback network" "$(container . 'ping -c 1 -W 1 127.0.0.1 >/dev/null && ls /sys/class/net')" "lo"

# Limits
is "limits reach Linux" "$(container '.linux.resources += {memory: {limit: 33554432, reservation: 16777216, swap: 33554432}, cpu: {shares: 512, quota: 50000, period: 100000, cpus: "1"}, pids: {limit: 9}}' \
  'cd /sys/fs/cgroup; cat memory.max memory.low memory.swap.max cpu.weight cpu.max cpuset.cpus.effective pids.max; nproc')" "33554432
16777216
0
59
50000 100000
1
9
1"
container '.linux.resources.memory = {limit: 33554432, swap: 33554432}' 'exec tail /dev/zero' >/dev/null
is "too much memory ends it" "$?" 137
says "too many processes are refused" "$(container '.linux.resources.pids.limit = 5' 'for i in 1 2 3 4 5 6 7; do sleep 1 & done; wait')" "can't fork"
used=$(container '.linux.resources.cpu = {quota: 20000, period: 100000}' '{ timeout 1 sh -c "while :; do :; done"; } 2>/dev/null; awk "/usage_usec/ { print (\$2 < 300000) ? \"held back\" : \$2 }" /sys/fs/cgroup/cpu.stat')
is "CPU time is held back" "$used" "held back"

# System calls: 97 is unshare, 198 is socket, 435 is clone3, 280 is bpf. The rights would allow them.
admin='.process.capabilities |= map_values(. + ["CAP_SYS_ADMIN", "CAP_BPF"])'
is "the system call list holds" "$(container "$admin" 'probe 97 0x20000; probe 280; probe 435; probe 198 38 5 0; probe 198 2 1 0; probe 1000')" "errno 1
errno 1
errno 38
errno 1
ok
errno 38"
is "and it's the list that does it" "$(container "$admin | del(.linux.seccomp)" 'probe 97 0x20000; probe 198 38 5 0')" "ok
errno 97"
same "every system call" . 'for n in $(seq 0 470); do case $n in 57|93|94|129|130|131|133|134|139|172|220|221|260|142|73|72|74|22|101|115|435|240|138|98|449|455|95|441) ;; *) echo "$n $(timeout 1 probe $n -1 -1 -1 -1 -1 -1)" ;; esac; done'

# Devices
disk='mknod /dev/disk b 254 0; dd if=/dev/disk of=/dev/null count=1 2>&1 | tail -1'
says "the VM's disk is out of reach" "$(container . "$disk")" "Operation not permitted"
says "unless a rule allows it" "$(container '.linux.resources.devices += [{allow: true, type: "b", major: 254, minor: 0, access: "rm"}]' "$disk")" "512 bytes"
is "extra devices" "$(container '.linux.devices = [{path: "/dev/a/fuse", type: "c", major: 10, minor: 229, fileMode: 384, uid: 7, gid: 8}]' 'stat -c "%a %u %g %t:%T" /dev/a/fuse')" "600 7 8 a:e5"

# Protected paths
is "hides what's about the whole VM" "$(container . 'cat /proc/keys /proc/timer_list; ls -A /sys/firmware')" ""
says "can't change kernel settings" "$(container "$admin" 'echo 1 >/proc/sys/vm/drop_caches; echo b >/proc/sysrq-trigger; echo 1 >/sys/kernel/mm/ksm/run')" "drop_caches: Read-only file system"
is "sets its own kernel settings" "$(container . 'cat /proc/sys/net/ipv4/ip_unprivileged_port_start')$(cat /proc/sys/net/ipv4/ip_unprivileged_port_start)" "01024"
is "a read-only image" "$(container '.root.readonly = true' 'touch /x; touch /dev/shm/y && echo written')" "touch: /x: Read-only file system
written"

# Mounts from outside
mkdir -p /outside/folder/inner && echo secret >/outside/file && mount -t tmpfs inner /outside/folder/inner
bind() { echo ".mounts += [{destination: \"$1\", type: \"bind\", source: \"$2\", options: [$3]}]"; }
is "shows a folder" "$(container "$(bind /new/deep/place /outside/folder '"rbind"')" 'echo hi >/new/deep/place/inner/x && cat /new/deep/place/inner/x')$(cat /outside/folder/inner/x)" "hihi"
is "shows a file" "$(container "$(bind /etc/there /outside/file '"bind", "ro"')" 'cat /etc/there; echo no >/etc/there')" "secret
sh: line 0: can't create /etc/there: Read-only file system"
is "read-only leaves what's inside alone, unless asked" "$(container "$(bind /a /outside/folder '"rbind", "ro"') | $(bind /b /outside/folder '"rbind", "rro"')" 'touch /a/x; touch /a/inner/x && echo written; touch /b/inner/x')" "touch: /a/x: Read-only file system
written
touch: /b/inner/x: Read-only file system"
is "without programs" "$(container "$(bind /bin2 /image/bin '"bind", "noexec"')" '/bin2/busybox true; echo $?')" "sh: line 0: /bin2/busybox: Permission denied
126"

# Users by name, which are looked up in the container
as() { container ".process.user = {username: \"$1\"}" 'id; echo $HOME'; }
is "a user by name" "$(container '.process.user = {username: "ftp"} | .process.env -= ["HOME=/root"]' 'id; echo $HOME')" "uid=21(ftp) gid=21(ftp) groups=21(ftp)
/var/lib/ftp"
is "a user in several groups" "$(as root | cut -c -72)" "uid=0(root) gid=0(root) groups=0(root),1(bin),2(daemon),3(sys),4(adm),6(
/root"
is "a user and a group by number" "$(as 1000:1001)" "uid=1000 gid=1001 groups=1001
/root"
says "a user who isn't there" "$(as nobody2)" "there is no user nobody2 in the container"
is "a user who isn't root can open their output" "$(config '.process.user.uid = 1000' sh -c 'echo opened >/dev/stdout'; /tests/runtime run test </dev/null 2>&1 | cat)" "opened"

# Images in layers
mkdir -p /run/root /work/top/etc /work/changes /work/desk && echo top >/work/top/etc/layered && mknod /work/top/etc/motd c 0 0
layered='.root = {path: "/run/root", layers: ["/work/top", "/image"], upper: "/work/changes", work: "/work/desk"}'
is "layers go on top of each other" "$(container "$layered" 'cat /etc/layered; ls /etc/motd; echo new >/etc/hostname; rm /etc/layered; grep -c "^overlay / " /proc/self/mounts')" "top
ls: /etc/motd: No such file or directory
1"
is "changes stay apart from them" "$(cat /work/changes/etc/hostname /work/top/etc/layered; ls /run/root)" "new
top"

# Images that try to get out
mkdir -p /evil && cp -a /image/. /evil/ && cd /evil
rm -rf proc && ln -s /etc proc
cd /work
says "an image can't replace /proc" "$(container '.root.path = "/evil"' 'echo ran')" "could not open /proc in the container"
rm /evil/proc && mkdir /evil/proc && ln -s /outside /evil/link && ln -s ../../../../../../outside /evil/up && rm -rf /evil/tmp
is "links in an image stay inside" "$(container ".root.path = \"/evil\" | $(bind /link/a /image/etc '"bind"') | $(bind /up/b /image/etc '"bind"')" 'ls /outside; ls /outside/a | head -1')$(ls /outside)" "a
b
alpine-releasefile
folder"
# While it sets up a container, the runtime has files open that lead outside. Whatever their numbers are:
for n in $(seq 0 15); do
  ln -sfn /proc/self/fd/$n /evil/tmp
  container ".root.path = \"/evil\" | $(bind /shared /outside/folder '"bind"') | $(bind /tmp/x /image/etc '"bind"')" 'echo ran'
  container ".process.cwd = \"/proc/self/fd/$n\"" 'echo ran'
done >links
is "links to open files aren't followed" "$(grep -c 'could not open .*: ' links) $(grep -c ran links) $(ls /outside/folder)" "32 0 inner"
exec 9</outside/file
is "files that were open don't end up inside" "$(container . 'cat <&9')" "sh: line 0: dup2(9,0): Bad file descriptor"
exec 9<&-
rm -rf /evil/dev && ln -s /outside /evil/dev
container '.root.path = "/evil" | .mounts |= map(select(.destination | startswith("/dev") | not))' 'true' >/dev/null
is "nor do devices end up outside" "$(ls /outside)" "file
folder"
is "starting it again works" "$(container . 'echo again')$(container . 'echo again')" "againagain"

# How it ends
status() { container . "$1" >/dev/null; echo $?; }
is "passes on the exit status" "$(status 'exit 7') $(status 'kill -9 $$; sleep 1') $(status 'sh -c "kill -9 \$\$"; exit $?')" "7 0 137"
config . nothing-here; got=$(run; echo $?)
is "a missing program" "$got" "runtime: \"nothing-here\": executable file not found in \$PATH
127"
config . /etc/passwd; got=$(run; echo $?)
is "a file that isn't a program" "$got" "runtime: \"/etc/passwd\": permission denied
126"
config . sh -c 'trap "echo stopping; exit 5" TERM; echo ready; while :; do sleep 0.1; done'
/tests/runtime run test >out 2>&1 &
pid=$!
until grep -q ready out; do sleep 0.05; done
is "runs as one thread" "$(grep Threads /proc/$pid/status)" "Threads:	1"
says "a name can't be used twice" "$(run)" "a container is already running"
kill -TERM $pid; wait $pid
is "passes on signals" "$? $(tail -1 out)" "5 stopping"
config '.linux.namespaces |= map(select(.type != "pid"))' sh -c 'sleep 1000 & sleep 1000 & echo started'
run >out
is "leaves nothing running" "$(cat out; pidof sleep)" "started"
killall sleep 2>/dev/null
container '.mounts |= map(if .type == "cgroup" then .options -= ["ro"] else . end)' 'mkdir -p /sys/fs/cgroup/a/b' >/dev/null
is "leaves no control groups" "$(find /sys/fs/cgroup/vial -mindepth 1 -type d)" ""
is "leaves no mounts" "$(grep -c -E 'image|evil' /proc/self/mounts)" "0"

# Configs it refuses
refuses() { says "refuses $1" "$(container "$2" 'echo ran')" "runtime: $3"; }
refuses "a terminal that nobody would control" '.process.terminal = true' "a terminal needs"
refuses "layers without a place for changes" '.root.layers = ["/image"]' "an image in layers needs"
refuses "hooks" '.hooks.prestart = [{path: "/x"}]' "the config uses hooks"
refuses "user namespaces" '.linux.namespaces += [{type: "user"}]' "user namespaces aren't supported"
refuses "a setting for the whole VM" '.linux.sysctl["vm.swappiness"] = "1"' "setting vm.swappiness would change the whole VM"
refuses "a right that doesn't exist" '.process.capabilities.bounding += ["CAP_X"]' "there is no capability called CAP_X"
refuses "a hidden end in a text" '.process.cwd = "/etc\u0000/x"' "could not"
refuses "a missing image" '.root.path = "/none"' "could not mount /none"
config . true; cp /tests/runtime /work/
says "refuses to start from where a container could change it" "$(/work/runtime run test 2>&1)" "a container could change this program"
echo "{" >config.json; says "refuses a broken config" "$(run)" "runtime: config.json is wrong"
says "refuses a name that's a path" "$(/tests/runtime run ../x 2>&1)" "isn't a name"

# Speed: how long a container that does nothing takes, from start to end
config . true
for r in "/tests/runtime run" "crun run" "runc run"; do
  start=$(cut -d ' ' -f 1 /proc/uptime)
  for n in $(seq 50); do $r test </dev/null || failed=1; done
  echo "$start $(cut -d ' ' -f 1 /proc/uptime)" | awk -v r="${r##*/}" '{ printf "time: %.1f ms with %s\n", ($2 - $1) * 1000 / 50, r }'
done
[ $failed = 0 ] && echo "done"
poweroff -f
