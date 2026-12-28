#!/bin/bash
. "$(dirname "$0")/lab.sh"
# A different program already has localhost on the requested port.
python3 - <<'PY'
import socket, subprocess
with socket.socket() as listener:
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    port = listener.getsockname()[1]
    result = subprocess.run(["docker","--context","vial","run","--rm","-p",f"{port}:8080","alpine:3.22","true"], stderr=subprocess.PIPE, text=True)
    print(result.stderr)
    assert result.returncode != 0 and "already allocated" in result.stderr
PY
