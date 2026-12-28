#!/bin/bash
. "$(dirname "$0")/lab.sh"
cd "$lab"
cat >compose.yaml <<'YAML'
services:
  web:
    image: node:22-alpine
    environment:
      PROJECT: ${COMPOSE_PROJECT_NAME}
    command: ["node", "/web.js"]
    ports: ["127.0.0.1::8000"]
    volumes: ["./web.js:/web.js:ro"]
  peer:
    image: node:22-alpine
    command: ["sleep", "900"]
YAML
cat >web.js <<'JS'
const http = require("node:http");
const crypto = require("node:crypto");
const server = http.createServer((req, res) => res.end(process.env.PROJECT));
server.on("upgrade", (req, socket) => {
  const key = req.headers["sec-websocket-key"];
  const accept = crypto.createHash("sha1")
    .update(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest("base64");
  socket.write("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n");
  let n = 0;
  const timer = setInterval(() => {
    const msg = Buffer.from(process.env.PROJECT + "-" + (++n));
    socket.write(Buffer.concat([Buffer.from([129, msg.length]), msg]));
  }, 100);
  socket.on("error", () => socket.destroy());
  socket.on("close", () => clearInterval(timer));
  socket.on("end", () => socket.destroy());
  socket.on("data", data => { if (data[0] === 136) socket.end(Buffer.from([136, 0])); });
});
server.listen(8000, "0.0.0.0");
JS
c() { local name=$1; shift; d compose -p "$name" "$@"; }
verify() {
  local address
  address=$(c "$1" port web 8000)
  curl -fsS --noproxy '*' --max-time 3 --retry 8 --retry-connrefused "http://$address/" | grep -x "$1"
  c "$1" exec -T peer node -e "fetch('http://web:8000/').then(r=>r.text()).then(s=>require('assert').equal(s,'$1'))"
}
for n in first second; do c "$n" up -d; verify "$n"; done
address=$(c first port web 8000)
node - "$address" <<'JS' &
const s = new WebSocket("ws://" + process.argv[2]);
const fail = setTimeout(() => process.exit(1), 45000);
let count = 0;
s.onmessage = event => {
  require("node:assert").equal(event.data, "first-" + (++count));
  if (count === 300) { clearTimeout(fail); s.close(); }
};
s.onclose = () => process.exit(count === 300 ? 0 : 1);
JS
client=$!
# Force the web service to get a new address while its client stays alive.
web_ip() { d inspect --format '{{.NetworkSettings.Networks.second_default.IPAddress}}' "$(c second ps -q web)"; }
old=$(web_ip)
c second rm -fs web
d run -d --name occupying --network second_default node:22-alpine sleep 300
c second up -d web
test "$old" != "$(web_ip)"
verify second
verify first
d rm -f occupying
# Exercise link loss and restoration without changing the Mac's network.
peer=$(c second ps -q peer)
d network disconnect second_default "$peer"
d network connect second_default "$peer"
verify second
c second down -t 1
wait "$client"
verify first
c first down -t 1
echo "ok: project isolation, DNS after replacement, reconnects and 300 WebSocket messages"
