#!/bin/bash
# Default to taking only the test container offline. For a real Wi-Fi or
# VPN handover, wait for the operator and check the same process afterwards.
. "$(dirname "$0")/lab.sh"
d network create moving
client=$(d run -d --network moving --name client node:22-alpine sleep 900)
probe() {
  d exec -e TARGET="$1" client node -e '
    const timer = setTimeout(() => process.exit(1), 8000);
    const socket = require("node:tls").connect({
      host: process.env.TARGET, servername: process.env.TARGET, port: 443, family: 4
    }, () => { clearTimeout(timer); socket.destroy(); });
    socket.on("error", () => process.exit(1));'
}
build_probe() {
  d build --no-cache --build-arg "TARGET=$1" - <<'DOCKER'
FROM node:22-alpine
ARG TARGET
RUN node -e 'const t=setTimeout(()=>process.exit(1),10000);const host=process.env.TARGET;const s=require("node:tls").connect({host,servername:host,port:443,family:4},()=>{clearTimeout(t);s.destroy()})'
DOCKER
}
probe example.com
build_probe example.com
if [ "${ROAM_MODE:-}" = manual ]; then
  read -r -p 'Switch Wi-Fi or VPN, then press Return to check the running VM. '
else
  d network disconnect moving client
  if probe example.com; then echo "Disconnected client still online"; exit 1; fi
  d network connect moving client
fi
for target in example.com ${ROAM_HOST:+"$ROAM_HOST"}; do
  for attempt in {1..6}; do
    if probe "$target"; then break; fi
    sleep 1
  done
  probe "$target"
  build_probe "$target"
done
test "$(d inspect --format '{{.Id}} {{.RestartCount}}' client)" = "$client 0"
echo "ok: DNS and outbound TLS recovered without restarting the client"
