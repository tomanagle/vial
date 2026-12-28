import docker
from testcontainers.core.container import DockerContainer

client = docker.from_env()
assert client.ping()
assert client.containers.run("alpine:3.22", ["echo", "SDK"], remove=True) == b"SDK\n"
with DockerContainer("alpine:3.22").with_command("sleep 60") as app:
    code, body = app.exec(["echo", "testcontainers"])
    assert code == 0 and body == b"testcontainers\n"
