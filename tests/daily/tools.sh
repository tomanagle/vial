#!/bin/bash
. "$(dirname "$0")/lab.sh"
cp -R tests/daily/tools "$lab/tools"
cd "$lab/tools"
export DOCKER_HOST="unix://$lab/.vial/run/docker.sock"
export TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE=/var/run/docker.sock
d pull alpine:3.22
runner() {
  d run --rm -v /var/run/docker.sock:/var/run/docker.sock -v "$lab/tools:/work" -w /work \
    -e TESTCONTAINERS_HOST_OVERRIDE=host.docker.internal "$1" sh -ec "$2"
}
if [ "$#" = 0 ]; then set -- node devcontainer python go java; fi
failed=0
for tool in "$@"; do
  echo "Checking $tool"
  case "$tool" in
    node)
      npm install --ignore-scripts --no-audit --no-fund testcontainers@12.2.4
      node client.cjs || { failed=1; continue; } ;;
    devcontainer)
      npm install --ignore-scripts --no-audit --no-fund @devcontainers/cli@0.93.0
      mkdir -p workspace/.devcontainer
      echo '{"image":"alpine:3.22","postCreateCommand":"echo ready > /tmp/ready"}' >workspace/.devcontainer/devcontainer.json
      cli=node_modules/.bin/devcontainer
      "$cli" up --workspace-folder "$PWD/workspace" &&
        "$cli" exec --workspace-folder "$PWD/workspace" sh -ec 'test "$(cat /tmp/ready)" = ready && echo edited >saved' &&
        grep -qx edited workspace/saved || { failed=1; continue; } ;;
    python)
      runner python:3.12-alpine 'pip install -q docker==7.1.0 testcontainers==4.13.3 && python client.py' || { failed=1; continue; } ;;
    go)
      runner golang:1.25-alpine 'go mod init example.org/check; go get github.com/testcontainers/testcontainers-go@v0.40.0; go run client.go' || { failed=1; continue; } ;;
    java)
      runner maven:3.9-eclipse-temurin-21 'mvn -q dependency:build-classpath -Dmdep.outputFile=libs; java -cp "$(cat libs)" Check.java' || { failed=1; continue; } ;;
    *) exit 1 ;;
  esac
  echo "ok: $tool"
done
exit "$failed"
