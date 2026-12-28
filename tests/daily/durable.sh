#!/bin/bash
. "$(dirname "$0")/lab.sh"
. tests/test_vm.sh
d run -d --name sentinel alpine:3.22 sleep 120
d volume create before
d tag alpine:3.22 local/probe:before
d network create before
d exec sentinel sync
pid=$(test_vm_pid)
d volume rm before
d volume create after
d network rm before
d network create after
d rmi local/probe:before
d tag alpine:3.22 local/probe:after
# No sync or graceful shutdown between the last acknowledgement and the cut.
kill -KILL "$pid"
for i in {1..100}; do kill -0 "$pid" 2>/dev/null || break; sleep .1; done
start_lab
d volume inspect after >/dev/null
d network inspect after >/dev/null
d image inspect local/probe:after >/dev/null
if d volume inspect before || d network inspect before || d image inspect local/probe:before; then exit 1; fi
echo 'ok: durable names after abrupt power loss'
