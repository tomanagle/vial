"""Both ends of the network benchmark. It runs on the Mac and in containers. See network.sh."""
import socket, sys, threading, time

SIZE = 1 << 20

def serve(port):
    """Does what the first byte of each connection says: s(ink), g(ive), e(cho)."""
    listener = socket.create_server(("0.0.0.0", port), backlog=1024)
    def handle(c):
        with c:
            c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            buffer = bytearray(SIZE)
            try:
                what = c.recv(1)
                if what == b"s":
                    while c.recv_into(buffer): pass
                elif what == b"g":
                    while True: c.sendall(buffer)
                else:
                    while (n := c.recv_into(buffer)): c.sendall(memoryview(buffer)[:n])
            except OSError:
                pass
    print("ready", flush=True)
    while True:
        threading.Thread(target=handle, args=(listener.accept()[0],), daemon=True).start()

def ask(host, port, what, seconds):
    """Prints Gbit/s, or how many round trips or connections there were in a second."""
    seconds = float(seconds)
    if what == "connect":
        n, start = 0, time.perf_counter()
        # The Mac keeps a port for each of them for a while, and has 16,384 for all programs.
        while n < 2500 and time.perf_counter() - start < seconds:
            with socket.create_connection((host, port), 5) as c:
                c.sendall(b"ehello")
                assert c.recv(5)
            n += 1
        print(f"{n / (time.perf_counter() - start):.0f}")
        return
    with socket.create_connection((host, port), 5) as c:
        c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        buffer, n = bytearray(SIZE), 0
        c.sendall({"send": b"s", "receive": b"g", "round": b"e"}[what])
        start = time.perf_counter()
        while (now := time.perf_counter()) - start < seconds:
            if what == "send":
                c.sendall(buffer); n += SIZE
            elif what == "receive":
                n += c.recv_into(buffer)
            else:
                c.sendall(b"x"); c.recv(1); n += 1
        print(f"{n / (now - start):.0f}" if what == "round" else f"{n * 8 / (now - start) / 1e9:.1f}")

if sys.argv[1] == "serve": serve(int(sys.argv[2]))
else: ask(sys.argv[2], int(sys.argv[3]), *sys.argv[4:6])
