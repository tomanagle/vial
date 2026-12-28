const http = require("node:http");
const fs = require("node:fs");
const version = "original";

http.createServer((request, response) => {
  fs.readFile("/output/latest", "utf8", (error, message) => {
    if (error) {
      response.writeHead(503).end("waiting for worker");
      return;
    }
    response.end(version + " " + message);
  });
}).listen(8080, "0.0.0.0");
