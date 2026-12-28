#!/bin/bash
# Compares Vial and OrbStack from a standing start: how long it takes until a first container has run, and how much
# memory they need while nothing happens. Usage: bench/start.sh [ROUNDS]
# It stops and starts OrbStack, so it refuses to run while OrbStack has running containers. It needs `make all`, and
# leaves OrbStack running. ONLY=vial leaves OrbStack alone. Vial gets a home folder of its own in build/bench-home.
set -euo pipefail
cd "$(dirname "$0")/.."
rounds=${1:-9}
image=alpine:3.22
orbstack="unix://$HOME/.orbstack/run/docker.sock"
stopped=36
if [ "${ONLY:-}" != vial ]; then
  running=$(docker -H "$orbstack" ps -q | wc -l) || { echo "OrbStack isn't running" >&2; exit 1; }
  [ "$running" -eq 0 ] || { echo "OrbStack has $((running)) running containers. Stop them first." >&2; exit 1; }
  docker -H "$orbstack" image inspect $image >/dev/null 2>&1 || { echo "OrbStack needs the image $image" >&2; exit 1; }
  stopped=$(docker -H "$orbstack" ps -aq | wc -l)
fi

export VIAL_HOME="$PWD/build/bench-home"
export DOCKER_CONFIG="$PWD/build/bench-home/docker"
export VIAL_DOMAINS="18080 18443"
unset DOCKER_CONTEXT DOCKER_HOST
# Without the plugins, `vial start` downloads them.
mkdir -p "$DOCKER_CONFIG/cli-plugins"
touch "$DOCKER_CONFIG/cli-plugins/docker-compose" "$DOCKER_CONFIG/cli-plugins/docker-buildx"
vial="$PWD/build/app/bin/vial" ours="unix://$VIAL_HOME/run/docker.sock"
$vial start >/dev/null
docker -H "$ours" pull -q $image >/dev/null
# As many containers that don't run as OrbStack has.
for ((n = $(docker -H "$ours" ps -aq | wc -l); n < stopped; n++)); do docker -H "$ours" create --label vial-bench $image true >/dev/null; done
finish() {
  docker -H "$ours" container prune -f --filter label=vial-bench >/dev/null 2>&1 || true
  $vial stop >/dev/null
}
trap finish EXIT

python3 -I - "$rounds" "$vial" "$ours" "$orbstack" $image "${ONLY:-}" "$PWD/build/app/" <<'PY'
import ctypes, struct, subprocess, sys, time
from statistics import median
rounds, vial, ours, theirs, image, only, app = int(sys.argv[1]), *sys.argv[2:]
MB = 1000 * 1000
lib = ctypes.CDLL("/usr/lib/libproc.dylib")

def run(*command): subprocess.run(command, check=True, capture_output=True, timeout=120)

def memory(pid):
    """What Activity Monitor shows as a process's memory."""
    b = ctypes.create_string_buffer(512)
    return 0 if lib.proc_pid_rusage(pid, 4, b) else struct.unpack_from("<8Q", b.raw, 16)[7]

def processes(tool):
    lines = subprocess.check_output(["/bin/ps", "-axwwo", "pid=,comm="], text=True).splitlines()
    found = [(int(p), c) for p, c in (l.split(None, 1) for l in lines)]
    # The window and the menu bar item of OrbStack are extra.
    if tool.name == "Vial": return [p for p, c in found if c.startswith(app)]
    return [p for p, c in found if "/OrbStack.app/Contents/Frameworks/" in c]

class Tool:
    def __init__(self, name, host, start, stop): self.name, self.host, self.start, self.stop = name, host, start, stop
    def docker(self, *command): run("docker", "-H", self.host, *command)
    def end(self):
        run(*self.stop)
        ends = time.time() + 60
        while processes(self):
            if time.time() > ends: sys.exit(f"{self.name} doesn't stop")
            time.sleep(0.05)
    def boot(self):
        at = time.perf_counter()
        run(*self.start)
        up = time.perf_counter()
        self.docker("run", "--rm", image, "true")
        return (up - at) * 1000, (time.perf_counter() - at) * 1000
    def used(self): return sum(memory(p) for p in processes(self)) / MB

tools = [Tool("Vial", ours, [vial, "start"], [vial, "stop"])]
if only != "vial": tools.append(Tool("OrbStack", theirs, ["orbctl", "start"], ["orbctl", "stop"]))

def show(what, values): print(f"{what:58}" + "".join(f"{v:>26}" for v in values), flush=True)
def spread(times): return f"{median(times):.0f} ({min(times):.0f} to {max(times):.0f}) ms"

show("", [t.name for t in tools])
for t in tools: t.end()
times = {t.name: [] for t in tools}
for n in range(rounds + 1):
    for t in tools:
        took = t.boot()
        # In the first round, the Mac still has to read the programs from its SSD.
        if n > 0: times[t.name].append(took)
        if n < rounds: t.end()
show("start", [spread([a for a, _ in times[t.name]]) for t in tools])
show("start, and then docker run --rm", [spread([b for _, b in times[t.name]]) for t in tools])

def settle(what, seconds):
    seen = {t.name: [] for t in tools}
    time.sleep(seconds - 5)
    for _ in range(5):
        time.sleep(1)
        for t in tools: seen[t.name].append(t.used())
    show(what, [f"{median(seen[t.name]):.0f} MB" for t in tools])
settle("memory 20 seconds after that", 20)
for t in tools: t.docker("run", "--rm", "--shm-size", "3g", image, "dd", "if=/dev/zero", "of=/dev/shm/file", "bs=1M", "count=2000")
settle("memory 5 seconds after a container that needed 2 GB", 6)
settle("memory 30 seconds after it", 25)
PY
