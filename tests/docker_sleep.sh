# Checks of projects that sleep for docker.sh, which has the functions they use.

# Whether a project is `running`, `asleep` or `stopped`.
rest_of() { echo "$(curl -s --unix-socket "$HOME/.vial/run/docker.sock" http://vial/vial/projects | tr '{' '\n' | sed -n "s/.*\"Name\":\"$1\",\"State\":\"\([a-z]*\)\".*/\1/p")"; }
nap() { "$vial" sleep "$1" >/dev/null; rest_of "$2"; }
# Whether a container has less than 5 MB in memory.
small() { d stats --no-stream --format '{{.MemUsage}}' "$1" | grep -Eq '^([0-4](\.[0-9]+)?MiB|[0-9.]+KiB) ' && echo small; }
lines() { d logs "$1" 2>&1 | wc -l | tr -d ' '; }

sleeping() {
  local shop="--label com.docker.compose.project=nap --network n-both" got port
  d network create n-both >/dev/null
  d run -d --name n-web $shop -p 127.0.0.1::80 -p 127.0.0.1::53/udp --health-cmd true --health-interval 200ms $image \
    sh -c 'nc -lk -p 80 -e echo hi & nc -lu -p 53 -e cat & while :; do echo tick; sleep 0.05; done' >/dev/null
  d run -d --name n-db $shop $image nc -lk -p 80 -e cat >/dev/null
  d run -d --name n-out --network n-both $image sleep 1000 >/dev/null
  port=$(mac_port n-web 80)
  is "before it sleeps" "$(hear 127.0.0.1 "$port"; until_is healthy d inspect n-web --format '{{.State.Health.Status}}')" "hi
healthy"
  is "vial sleep" "$("$vial" sleep nap; "$vial" sleep n-db; rest_of nap)" "nap is asleep. It wakes up when something needs it.
nap is asleep. It wakes up when something needs it.
asleep"
  has "vial status says what's asleep" "$("$vial" status)" "nap"
  got=$(lines n-web); sleep 1
  is "its programs stop" "$(lines n-web)" "$got"
  is "docker shows it as before" "$(d ps --filter name=n-web --filter name=n-db --format '{{.Names}} {{.State}}' | sort; d inspect n-web --format '{{.State.Health.Status}} {{.State.Health.FailingStreak}}'; rest_of nap)" "n-db running
n-web running
healthy 0
asleep"
  is "a connection from the Mac wakes it" "$(nc -w 2 127.0.0.1 "$port" </dev/null; rest_of nap; until_is more sh -c "[ \$(docker --context vial logs n-web 2>&1 | wc -l) -gt $got ] && echo more")" "hi
running
more"
  is "a datagram from the Mac wakes it" "$(nap nap nap; echo ask | nc -u -w 1 127.0.0.1 "$(mac_port n-web 53/udp)"; rest_of nap)" "asleep
ask
running"
  is "another container wakes it" "$(nap nap nap; from n-out n-web 80; rest_of nap)" "asleep
hi
running"
  is "vial wake" "$(nap nap nap; "$vial" wake n-web; rest_of nap)" "asleep
nap is awake.
running"
  is "docker exec wakes it" "$(nap nap nap; d exec n-db echo in; rest_of nap)" "asleep
in
running"
  is "docker cp into it wakes it" "$(nap nap nap; echo new >"$HOME/n-file"; d cp -q "$HOME/n-file" n-db:/new; rest_of nap; d exec n-db cat /new)" "asleep
running
new"

  # What's said on a connection that has been there for a while.
  d exec n-out sh -c '(echo one; sleep 2; echo two; sleep 2) | nc n-db 80 >/heard' 2>/dev/null & sleep 1
  is "data on a connection from before" "$(nap nap nap; d exec n-out cat /heard; until_is "one
two" d exec n-out cat /heard; rest_of nap; wait)" "asleep
one
one
two
running"
  is "a new container of the project" "$(nap nap nap; d run --rm $shop $image nc -w 2 n-db 80 </dev/null; rest_of nap)" "asleep
running"
  is "docker pause, and then a connection" "$(nap nap nap; d pause n-db; from n-out n-web 80; d inspect n-db --format '{{.State.Status}}'; d unpause n-db; echo hi | d exec -i n-out nc -w 2 n-db 80)" "asleep
n-db
hi
paused
n-db
hi"
  is "healthy after all that" "$(d inspect n-web --format '{{.State.Health.Status}} {{.State.Health.FailingStreak}}')" "healthy 0"
  is "docker stop" "$(nap nap nap; d stop -t 0 n-db; from n-out n-web 80; nap n-web nap; d rm -f n-web; rest_of nap)" "asleep
n-db
hi
asleep
n-web
stopped"
  d rm -f n-db n-out >/dev/null; d network rm n-both >/dev/null
}

# What programs have in memory goes to the disk and back.
storing() {
  d run -d --name n-full --tmpfs /t $image sh -c '
    x=$(head -c 30000000 /dev/urandom | base64); head -c 30000000 /dev/urandom >/t/x
    check() { echo "$x" | md5sum; md5sum </t/x; }
    trap "check; exit 5" TERM; trap check USR1; check; while :; do sleep 0.05; done' >/dev/null
  until_is 2 lines n-full >/dev/null
  is "one container" "$("$vial" sleep n-full)" "n-full is asleep. It wakes up when something needs it."
  is "it takes little memory" "$(sleep 5; until_is small small n-full)" "small"
  is "docker kill wakes it" "$(d kill -s USR1 n-full; until_is 4 lines n-full; rest_of n-full)" "n-full
4
running"
  is "docker stop lets it finish" "$(nap n-full n-full; sleep 6; d stop -t 20 n-full; d inspect n-full --format '{{.State.ExitCode}}'; lines n-full)" "asleep
n-full
5
6"
  is "its memory is as it was" "$(d logs n-full | sort | uniq -c | awk '{ print $1 }')" "3
3"
  d rm n-full >/dev/null
}

# Projects that sleep by themselves after 10 seconds, except when something needs them.
napping() {
  local nap="--label vial.sleep=10s" port slow
  has "a label that makes no sense" "$(d create --label vial.sleep=soon $image true 2>&1)" "invalid label vial.sleep: 'soon' isn't a time such as 15m"
  has "a very short nap" "$(d create --label vial.sleep=1s $image true 2>&1)" "can't sleep after less than 10 seconds"
  d network create n-nap >/dev/null
  local pair="$nap --network n-nap --label com.docker.compose.project=n-pair"
  d run -d --name n-one $pair $image nc -lk -p 80 -e echo hi >/dev/null
  # What a project's containers say to each other isn't a reason to stay awake.
  d run -d --name n-two $pair $image sh -c 'while :; do nc -w 1 n-one 80 </dev/null; sleep 0.5; done' >/dev/null
  d run -d --name n-asked $nap -p 127.0.0.1::80 $image $(says 80 hi) >/dev/null
  d run -d --name n-slow $nap -p 127.0.0.1::80 $image nc -l -p 80 -e sh -c 'read x; sleep 15; echo $x' >/dev/null
  d run -d --name n-busy $nap --cpus 0.2 $image sh -c 'while :; do :; done' >/dev/null
  d run -d --name n-used $nap $image sleep 1000 >/dev/null
  d run -d --name n-never $image sleep 1000 >/dev/null
  d exec n-used sleep 1000 2>/dev/null & local program=$!
  port=$(mac_port n-slow 80); (echo late; sleep 20) | nc -w 30 127.0.0.1 "$port" >"$HOME/n-late" & slow=$!
  port=$(mac_port n-asked 80)
  is "requests keep it awake" "$(for _ in $(seq 13); do nc -w 2 127.0.0.1 "$port" </dev/null; sleep 1; done | sort | uniq -c | tr -s ' '; rest_of n-asked)" " 13 hi
running"
  is "idle projects sleep" "$(until_is asleep rest_of n-pair)" "asleep"
  is "others don't" "$(for name in n-slow n-busy n-used n-never; do echo "$name $(rest_of $name)"; done)" "n-slow running
n-busy running
n-used running
n-never running"
  is "an answer that takes a while" "$(until_is late cat "$HOME/n-late")" "late"
  d rm -f n-one n-two n-asked n-slow n-busy n-used n-never >/dev/null; d network rm n-nap >/dev/null
  wait $program $slow
}

# What a project shares with others can keep it from sleeping, because nobody could tell when it's needed.
sharers() {
  d volume create n-data >/dev/null
  d run -d --name n-a -v n-data:/data $image sleep 1000 >/dev/null
  is "a volume of its own" "$(nap n-a n-a)" "asleep"
  d run -d --name n-b -v n-data:/data $image sleep 1000 >/dev/null
  is "someone else starts to use the volume" "$(rest_of n-a; "$vial" sleep n-a 2>&1; echo $?)" "running
vial: n-a can't sleep: n-a shares the volume n-data with n-b, which isn't part of it
1"
  d run -d --name n-c --network container:n-b $image sleep 1000 >/dev/null
  has "a network of someone else's" "$("$vial" sleep n-c 2>&1)" "n-c can't sleep: n-c shares its network or processes with n-b"
  has "what isn't there" "$("$vial" sleep n-nothing 2>&1)" "No such project or container: n-nothing"
  d stop -t 0 n-b >/dev/null
  has "what isn't running" "$("$vial" sleep n-b 2>&1)" "n-b isn't running"
  d rm -f n-a n-b n-c >/dev/null; d volume rm n-data >/dev/null
}
