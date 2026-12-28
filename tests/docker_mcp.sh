# `vial mcp`, the way an agent uses it: one JSON message per line. Part of tests/docker.sh.

# Starts one that works in folder $1, with the rest as its arguments. It reads from descriptor 5 and writes to 6.
hire() {
  local pipes; pipes=$(mktemp -d)
  mkfifo "$pipes/in" "$pipes/out"
  (cd "$1" && exec "$vial" mcp "${@:2}" <"$pipes/in" >"$pipes/out") & hired=$!
  exec 5>"$pipes/in" 6<"$pipes/out"
  rm -r "$pipes"
}
# Hangs up, and sets `ended` to how it ended.
dismiss() { exec 5>&-; wait $hired; ended=$?; exec 6<&-; }
send_call() {
  asked=$((asked + 1))
  jq -nc --arg tool "$1" --argjson arguments "$2" --argjson id $asked '{jsonrpc: "2.0", $id, method: "tools/call", params: {name: $tool, $arguments, _meta: {"io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": {}, "io.modelcontextprotocol/clientInfo": {name: "tester", version: "1"}}}}' >&5
}
read_answer() { local line; read -r -t 60 line <&6; jq -r '(if .result.isError then "refused: " else "" end) + (.result.content[0].text // .error.message)' <<<"$line"; }
# Uses tool $1 with the arguments in $2.
use() { send_call "$1" "$2"; read_answer; }

agents() {
  # The shell of macOS would take some of the JSON apart.
  set +B
  local work="$PWD/build/test-home/agents" asked=0 hired ended got place
  mkdir -p "$work/shop/.git" "$work/shop/src" "$work/private"
  echo code >"$work/shop/src/a"; ln -s ../private "$work/shop/link"
  d run -d --name a-broken $image sh -c 'echo starting; echo "Error: DATABASE_URL is not set" >&2; exit 3' >/dev/null
  d run -d --name a-theirs --expose 5432 $image nc -lk -p 5432 -e cat >/dev/null
  d volume create a-data >/dev/null
  hire "$work/shop/src"

  has "an agent finds out why a container fails" "$(use overview '{"project": ""}' | jq -c '.projects[].containers[] | select(.name == "a-broken") | [.problem, .recent_errors[0], .yours]')" 'exit code 3: the program says that it failed","Error: DATABASE_URL is not set",false]'
  has "it can't stop what isn't its own" "$(use stop '{"container": "a-theirs", "even_if_used": true}')" "refused: a-theirs isn't yours"
  is "or anything else with it" "$(for t in remove start; do use $t '{"container": "a-theirs"}'; done | grep -c "isn't yours"; use exec '{"container": "a-theirs", "command": ["id"]}' | grep -c "isn't yours"; use remove '{"volume": "a-data"}' | grep -c "isn't yours"; use run '{"image": "'$image'", "volumes": ["a-data:/d"]}' | grep -c "isn't yours"; d inspect -f '{{.State.Status}}' a-theirs)" "2
1
1
1
running"

  got=$(use run '{"image": "'$image'", "name": "a-mine", "command": ["nc", "-lk", "-p", "7000", "-e", "cat"], "ports": ["17099:7000"], "folders": ["src:/src:ro"], "volumes": ["a-new:/new"]}')
  is "it starts one that's ready" "$(jq -r '.name, .result, .ports[]' <<<"$got"; d port a-mine; d exec a-mine cat /src/a)" "a-mine
ready
localhost:17099 -> 7000
7000/tcp -> 127.0.0.1:17099
code"
  is "files outside of its project stay there" "$(for f in ../private link link/new nothing / /var/run/docker.sock; do use run '{"image": "'$image'", "folders": ["'$f':/d"]}' | grep -c '^refused: .*\(where you work\|no folder\)'; done | tr -d '\n'; ls "$work/private")" "111111"
  is "a command, its input and how it ended" "$(use exec '{"container": "a-mine", "command": ["sh", "-c", "cat; echo $A; pwd; exit 7"], "input": "hello\n", "env": {"A": "b"}, "folder": "/src"}')" "exit code 7
hello
b
/src"
  has "a command that takes too long" "$(use exec '{"container": "a-mine", "command": ["sh", "-c", "echo begun; sleep 77 & sleep 78"], "seconds": 1}' | tr '\n' ' ')" "refused: The command took too long, so it was ended. For more time, set seconds. It said: begun"
  is "nothing is left of it" "$(until_is 0 sh -c "docker --context vial exec a-mine ps | grep -c 'sleep 7'")" 0
  got=$(use exec '{"container": "a-mine", "command": ["sh", "-c", "head -c 30000000 /dev/zero | tr \"\\\\0\" x; echo the end"]}')
  has "a lot of output" "${#got} ${got: -8}" " xthe end"; [ ${#got} -lt 21000 ] || say FAILED "a lot of output is cut"

  # Lines that came at once have the same time, so a place in the log has to count them.
  got=$(use run '{"image": "'$image'", "name": "a-burst", "command": ["sh", "-c", "seq 3000; while [ ! -e /go ]; do sleep 0.1; done; echo more; sleep 1000"], "until": "started"}')
  use wait '{"container": "a-burst", "log": "3000"}' >/dev/null
  place=$(use logs '{"container": "a-burst", "lines": 1}' | sed -n 's/.*after="\(.*\)"$/\1/p')
  has "nothing is new in a log" "$(use logs '{"container": "a-burst", "after": "'$place'"}')" "a-burst: no new lines"
  d exec a-burst touch /go
  has "waiting for a line" "$(use wait '{"container": "a-burst", "log": "more"}')" '"result":"ready"'
  has "and then only that is" "$(use logs '{"container": "a-burst", "after": "'$place'"}' | tr '\n' ' ')" "a-burst: 1 new line, since "

  # Somebody on the Mac is connected to it.
  (sleep 60 | nc 127.0.0.1 17099 >/dev/null) & local visitor=$!
  got=$(until_is 1 sh -c "docker --context vial exec a-mine netstat -tn | grep -c ESTABLISHED")
  has "it hears who uses its container" "$(use stop '{"container": "a-mine"}')" "refused: a-mine is in use: this Mac has 1 connection to port 7000"
  has "and can stop it anyway" "$(use stop '{"container": "a-mine", "even_if_used": true}')" "a-mine was stopped"
  pkill -P $visitor; wait $visitor 2>/dev/null

  # The answer to the second call comes while the first still waits, and there's none to one that was cancelled.
  send_call wait '{"container": "a-burst", "until": "ended", "seconds": 50}'
  has "two calls at once" "$(use wait '{"container": "a-broken"}')" '"result":"failed","why":"exit code 3'
  echo '{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":'$asked'}}' >&5
  send_call wait '{"container": "a-burst", "until": "ended", "seconds": 50}'
  sleep 0.3; dismiss
  is "an agent that hangs up" "$ended" 0

  # The next one in this folder has the same rights, and this one a few more.
  hire "$work/shop" --allow a-theirs --allow a-data
  asked=100
  echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"older","version":"1"}}}' >&5
  read -r -t 60 got <&6
  is "an older agent" "$(jq -r .result.protocolVersion <<<"$got")" "2025-06-18"
  echo '{"jsonrpc":"2.0","method":"notifications/initialized"}' >&5
  is "what's its own, and what it was allowed" "$(for c in a-mine a-burst a-theirs; do use remove '{"container": "'$c'"}'; done | cut -d . -f 1; for v in a-new a-data; do use remove '{"volume": "'$v'"}'; done | cut -d , -f 1; use remove '{"container": "a-broken"}' | cut -d , -f 1)" "a-mine is gone
a-burst is gone
a-theirs is gone
The volume a-new is gone
The volume a-data is gone
refused: a-broken isn't yours"

  has "a machine for an agent" "$(use create_machine '{"image": "alpine", "name": "a-box", "seconds": 120}')" '"name":"a-box","result":"ready"'
  is "it sees nothing of the Mac's" "$(use exec '{"machine": "a-box", "command": ["sh", "-c", "sudo id -un; pwd; mount | grep -c virtiofs"]}' | sed "/^\$/d"; use remove '{"machine": "a-box"}'; m ls | grep -c a-box)" "exit code 1
root
/home/$(id -un)
0
a-box is gone.
0"
  dismiss
  is "ending it" "$ended" 0
  has "in a terminal, it says what it's for" "$(expect -c "spawn -noecho $vial mcp; expect eof" | tr -d '\r')" "claude mcp add --scope user vial -- "
  d rm a-broken >/dev/null
}
