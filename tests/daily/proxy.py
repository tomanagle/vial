"""Host a single TLS target behind a loopback-only CONNECT endpoint."""
import http.server
import pathlib
import ssl
import subprocess
import sys

folder = pathlib.Path(sys.argv[1])
cert = folder / "cert.pem"
key = folder / "key.pem"
config = folder / "local.cnf"
config.write_text("""[req]
distinguished_name=dn
prompt=no
x509_extensions=ext
[dn]
CN=service.invalid
[ext]
subjectAltName=DNS:service.invalid
basicConstraints=critical,CA:TRUE
""")
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-config", str(config), "-days", "1", "-keyout", str(key),
                "-out", str(cert)], check=True, stderr=subprocess.PIPE)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(cert, key)


class Service(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", "13")
        self.end_headers()
        self.wfile.write(b"through-proxy")


class Tunnel(http.server.BaseHTTPRequestHandler):
    def do_CONNECT(self):
        if self.path != "service.invalid:443":
            self.send_error(403)
            return
        self.send_response(200)
        self.end_headers()
        try:
            with context.wrap_socket(self.connection, server_side=True) as tls:
                Service(tls, self.client_address, self.server)
        except ssl.SSLError:
            pass  # Expected for the first request without the local CA.


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Tunnel) as server:
    (folder / "port").write_text(str(server.server_port))
    server.serve_forever()
