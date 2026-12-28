const { GenericContainer, Wait } = require("testcontainers");

async function run() {
  const server = await new GenericContainer("busybox:1.37")
    .withCommand(["sh", "-ec", "echo vial >/index.html; exec httpd -f -h /"])
    .withExposedPorts(80)
    .withWaitStrategy(Wait.forHttp("/", 80).forStatusCode(200))
    .start();
  try {
    const url = "http://" + server.getHost() + ":" + server.getMappedPort(80);
    require("node:assert/strict").equal(await (await fetch(url)).text(), "vial\n");
  } finally {
    await server.stop();
  }
}
run().catch(error => { console.error(error); process.exitCode = 1; });
