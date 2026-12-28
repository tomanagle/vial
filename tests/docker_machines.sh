# Linux machines, with systemd in Debian and OpenRC in Alpine. Part of tests/docker.sh.

m() { "$vial" machine "$@" </dev/null 2>&1; }
in_debian() { "$vial" machine shell m-debian -- "$@"; }
in_alpine() { "$vial" machine shell m-alpine -- "$@"; }
secure() { ssh -F "$HOME/.ssh/config" -o ConnectTimeout=20 "$@"; }

machines() {
  local folder="$PWD/build/test-home/m-files"
  mkdir -p "$folder"
  has "no machine yet" "$(m ls; m shell)" "vial machine create ubuntu"
  # Compare the same disposable file with and without the default home mount.
  echo shared >"$folder/marker"
  has "machine without Mac files" "$(m create --no-mac-files alpine m-private)" "m-private is ready"
  is "private machine cannot see the marker" "$(m shell m-private -- sh -c 'test ! -e "$1" && echo private' sh "$folder/marker")" private
  m rm --yes m-private >/dev/null
  m create alpine m-alpine >/dev/null &
  has "making a machine" "$(m create debian:13 m-debian)" "m-debian is ready"
  wait $!
  is "names that don't work" "$(m create alpine m-alpine | cut -d . -f 1; m create alpine Not_This | grep -c 'Invalid machine name'; m stop ../x)" "vial: There's a machine called m-alpine already
1
vial: No such machine: ../x"
  has "an image that isn't a system" "$(m create hello-world m-none)" "isn't a Linux distribution"
  is "vial machine ls" "$(m ls | awk '{ print $1, $2, $3 }')" "NAME IMAGE STATE
m-alpine alpine running
m-debian debian:13 running"
  is "docker doesn't see them" "$(d ps -a --format '{{.Names}}' | grep -c '^m-'; status d inspect m-debian; status d stop m-debian; d images | grep -c debian)" "0
1
1
0"
  is "all services run" "$(in_debian sh -c 'systemctl is-system-running --wait; systemctl --user is-system-running --wait' </dev/null)" "running
running"
  is "who and where you are" "$(cd "$folder" && in_debian sh -c 'id -un; pwd; hostname; echo $LANG; sudo id -un; date +%Z' </dev/null)" "$(id -un)
$(cd "$folder" && pwd -P)
m-debian
C.UTF-8
root
$(date +%Z)"
  is "the graphics chip" "$(in_debian sh -c 'ls /dev/dri; : </dev/dri/renderD128 && echo open' </dev/null)" "card0
renderD128
open"
  is "input, errors and how it ended" "$(echo hello | in_alpine sh -c 'cat; echo err >&2; exit 7' 2>/dev/null; echo $?; in_alpine sh -c 'echo err >&2' 2>&1 >/dev/null </dev/null)" "hello
7
err"
  has "a terminal" "$(expect -c "set timeout 20; set stty_init {rows 30 columns 100}; spawn -noecho $vial machine shell m-debian; expect {\\$ }; send \"stty size; tty\r\"; expect {pts}; expect {\\$ }; send \"sleep 50\r\"; sleep 0.5; send \003; expect {\\$ }; send \"exit 4\r\"; expect eof; catch wait r; puts \"ended [lindex \$r 3]\"" | tr -d '\r')" "ended 4"
  is "default machine sees the marker" "$(in_debian cat "$folder/marker" </dev/null)" shared
  in_debian sh -c "echo from >'$folder/there'" </dev/null
  is "files of the Mac" "$(cat "$folder/there"; stat -f %Su "$folder/there")" "from
$(id -un)"
  in_debian sh -c 'echo stays >~/kept; sudo hostnamectl hostname other' </dev/null
  is "off and on again" "$(m restart m-debian; in_debian sh -c 'cat ~/kept; hostname; systemctl --user is-system-running' </dev/null)" "m-debian runs again.
stays
other
running"
  in_debian sudo reboot </dev/null >/dev/null 2>&1
  is "a restart from inside" "$(sleep 1; until_is stays in_debian sh -c 'cat ~/kept' </dev/null; m ls | grep m-debian | awk '{ print $3 }')" "stays
running"
  # Nothing to publish: what listens in a machine is on localhost, too.
  in_alpine sh -c "nohup nc -lk -s 127.0.0.1 -p 18431 -e echo own >/dev/null 2>&1 & nohup nc -lk -p 80 -e sh -c '$serve' >/dev/null 2>&1 &" </dev/null
  is "ports on localhost" "$(until_is own nc -w 2 localhost 18431; m ls | grep m-alpine | awk '{ print $4 }')" "own
18431"
  has "its name in a browser" "$(get http://m-alpine.vial.local:18080/x)" "m-alpine GET /x"
  secured
  in_alpine sudo poweroff </dev/null >/dev/null 2>&1
  is "off from inside" "$(for _ in $(seq 100); do m ls | grep -q 'm-alpine.*off' && break; sleep 0.1; done; m ls | grep m-alpine | awk '{ print $3 }'; m shell m-alpine)" "off
vial: m-alpine is off. Turn it on with: vial machine start m-alpine"
  is "machines in vial ui" "$(type_in 4 =m-alpine '=start m-alpine' x '=m-alpine runs.' =running x '=has stopped.' q)" fine
}

secured() {
  local settings="$HOME/.ssh/config"
  mkdir -p -m 700 "$HOME/.ssh"; printf 'Host other\n  Port 3\n' >"$settings"; chmod 640 "$settings"
  has "vial machine ssh" "$(m ssh; m ssh)" "ssh m-alpine.vial.local"
  is "it's in the settings once, and they keep their rights" "$(grep -c Include "$settings"; tail -2 "$settings"; stat -f %Sp "$settings" "$HOME/.vial/ssh/key")" "1
Host other
  Port 3
-rw-r-----
-rw-------"
  is "ssh" "$(for n in m-alpine m-debian; do echo in | secure $n.vial.local 'cat; id -un; echo err >&2; exit 5' 2>/dev/null; echo $?; done; secure root@m-debian.vial.local id -un </dev/null)" "in
$(id -un)
5
in
$(id -un)
5
root"
  is "a session of its own" "$(secure m-debian.vial.local 'grep -c session- /proc/self/cgroup; systemctl --user is-system-running' </dev/null)" "1
running"
  head -c 50000000 /dev/urandom >"$HOME/m-big"
  scp -q -F "$settings" "$HOME/m-big" m-debian.vial.local:/tmp/ && scp -q -F "$settings" m-debian.vial.local:/tmp/m-big "$HOME/m-back"
  is "copying with scp" "$(status cmp "$HOME/m-big" "$HOME/m-back")" 0
  rm -f "$HOME/m-big" "$HOME/m-back"
  has "a machine that isn't there" "$(secure m-none.vial.local true 2>&1 </dev/null)" "No such machine: m-none"
  is "nothing is left of a connection" "$(sleep 0.5; in_debian sh -c 'pgrep -c sshd-session' </dev/null)" 0
  m ssh --undo >/dev/null
  is "vial machine ssh --undo" "$(cat "$settings"; ls -A "$HOME/.vial/ssh")" "Host other
  Port 3"
}

# After everything was stopped and started, and cut off once.
machines_again() {
  m ls | grep -q m-debian || return
  is "machines after a restart" "$(in_debian sh -c 'cat ~/kept' </dev/null; m ls | awk '/^m-/ { print $1, $3 }')" "stays
m-alpine off
m-debian running"
  is "deleting them" "$(m rm m-debian; m rm --yes m-debian; m rm --yes m-alpine; m ls | grep -c '^m-')" "vial: that would delete every file in m-debian; add --yes if you mean it
m-debian is gone.
m-alpine is gone.
0"
}
