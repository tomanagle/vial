# Checks of networks, published ports and names for docker.sh, which has the functions they use.
# Docker gives the same answers. OrbStack differs in two: its networks aren't apart, and it takes
# connections to ports of this Mac where nobody listens.

# A program that says something to everyone who connects to a port.
says() { echo "nc -lk -p $1 -e echo $2"; }
# What someone on this Mac hears from a port. A published port takes connections before the
# container's program does, so it may take more than one try.
hear() { for _ in $(seq 40); do got=$(nc -w 2 "$1" "$2" </dev/null) && [ -n "$got" ] && break; sleep 0.05; done; echo "$got"; }
from() { d exec "$1" nc -w 2 "$2" "$3" </dev/null 2>&1; }
mac_port() { d port "$1" "$2" | head -1 | sed 's/.*://'; }

networks() {
  is "docker network create, ls and rm" "$(d network create t-list | wc -c | tr -d ' '; d network ls --filter name=t-list --format '{{.Name}} {{.Driver}} {{.Scope}}'; d network rm t-list; d network ls -q --filter name=t-list)" "65
t-list bridge local
t-list"
  is "the first networks" "$(d network ls --filter type=builtin --format '{{.Name}} {{.Driver}}' | sort)" "bridge bridge
host host
none null"
  has "an address, and a way out" "$(d run --rm $image sh -c 'ip -4 -o addr show eth0; ip route; ip link show eth0')" "default via "
  is "no network" "$(d run --rm --network none $image sh -c 'ip -o link | wc -l; ip route')" "1"

  d network create --subnet 10.77.0.0/24 --gateway 10.77.0.254 --label a=b t-shop >/dev/null
  is "docker network inspect" "$(d network inspect t-shop --format '{{(index .IPAM.Config 0).Subnet}} {{(index .IPAM.Config 0).Gateway}} {{.Labels}} {{.Internal}} {{len .Containers}}')" "10.77.0.0/24 10.77.0.254 map[a:b] false 0"
  d run -d --name t-web --network t-shop --network-alias t-shelf --ip 10.77.0.9 $image $(says 80 hi) >/dev/null
  d run -d --name t-guest --network t-shop $image sleep 1000 >/dev/null
  is "the address someone asks for" "$(d inspect t-web --format '{{(index .NetworkSettings.Networks "t-shop").IPAddress}}'; d exec t-web hostname -i)" "10.77.0.9
10.77.0.9"
  is "containers find each other" "$(until_is hi from t-guest t-web 80; from t-guest t-shelf 80; from t-guest 10.77.0.9 80)" "hi
hi
hi"
  is "who is at an address" "$(d exec t-guest nslookup 10.77.0.9 | grep -o 'name = .*')" "name = t-web.t-shop"
  has "an address that's taken" "$(d run --rm --network t-shop --ip 10.77.0.9 $image true 2>&1)" "Address already in use"
  has "removing a network in use" "$(d network rm t-shop 2>&1)" "has active endpoints"
  has "a network that's there already" "$(d network create t-shop 2>&1)" "network with name t-shop already exists"
  has "a network that overlaps" "$(d network create --subnet 10.77.0.128/25 t-over 2>&1)" "Pool overlaps with other one on this address space"
  has "a network that isn't there" "$(d run --rm --network t-nothing $image true 2>&1)" "network t-nothing not found"
  has "an address without a subnet" "$(d run --rm --ip 172.17.0.99 $image true 2>&1)" "user-specified IP address is supported on user-defined networks only"

  # With an IPv6 server in the list, this C library asks all of them the way that Java does.
  is "names for sockets that do both IPv4 and IPv6" "$(d run --rm --network t-shop $image sh -c 'printf "nameserver 127.0.0.11\nnameserver ::1\n" >/etc/resolv.conf; getent ahostsv4 t-web | wc -l | tr -d " "')" 2
  is "names from a server of its own" "$(d run --rm --network t-shop --dns 1.1.1.1 $image sh -c 'nc -w 2 t-web 80; ping -c 1 -W 5 one.one.one.one | grep -o "1 packets received"')" "hi
1 packets received"

  d network create t-other >/dev/null
  d run -d --name t-far --network t-other $image sleep 1000 >/dev/null
  is "networks are apart" "$(from t-far t-web 80 | tail -1; from t-far 10.77.0.9 80; echo "status $?")" "nc: bad address 't-web'
status 1"
  d network connect --alias t-late t-shop t-far
  is "docker network connect" "$(until_is hi from t-far t-web 80; d exec t-far sh -c 'ls /sys/class/net | tr "\n" " "'; d exec t-guest ping -c 1 -W 2 t-late | grep -o '1 packets received')" "hi
eth0 eth1 lo 1 packets received"
  has "connecting twice" "$(d network connect t-shop t-far 2>&1)" "already exists in network t-shop"
  d network disconnect t-shop t-far
  is "docker network disconnect" "$(d exec t-far sh -c 'ls /sys/class/net | tr "\n" " "'; from t-far 10.77.0.9 80; echo "status $?")" "eth0 lo status 1"

  is "the network of another container" "$(d run --rm --network container:t-web $image sh -c 'hostname -i; nc -w 2 127.0.0.1 80')" "10.77.0.9
hi"
  is "a container keeps its networks" "$(d restart -t 0 t-web; until_is hi from t-guest t-web 80)" "t-web
hi"
  d rm -f t-web >/dev/null
  is "a name goes with its container" "$(from t-guest t-web 80)" "nc: bad address 't-web'"

  d network create --internal t-inside >/dev/null
  d run -d --name t-cell --network t-inside $image $(says 80 in) >/dev/null
  is "an internal network" "$(d run --rm --network t-inside $image sh -c 'nc -w 2 t-cell 80; ip route | grep -c default; nc -w 2 1.1.1.1 80 2>/dev/null; echo "status $?"')" "in
0
status 1"
  # Containers for VPNs pass on what others send. Here, that leads from one network to another.
  d run -d --name t-router --network t-shop $image sleep 1000 >/dev/null; d network connect t-other t-router
  d run -d --name t-beyond --cap-add NET_ADMIN --network t-other $image $(says 80 beyond) >/dev/null
  router() { d inspect -f "{{(index .NetworkSettings.Networks \"$1\").IPAddress}}" t-router; }
  d exec t-beyond ip route replace default via "$(router t-other)"
  is "a way through another container" "$(d run --rm --cap-add NET_ADMIN --network t-shop $image sh -c "ip route replace default via $(router t-shop); nc -w 2 $(d inspect -f '{{(index .NetworkSettings.Networks "t-other").IPAddress}}' t-beyond) 80")" "beyond"
  d rm -f t-guest t-far t-cell t-router t-beyond >/dev/null
  d network rm t-shop t-other t-inside >/dev/null
}

ports() {
  d run -d --name t-port -p 127.0.0.1::80 -p 127.0.0.1::53/udp $image sh -c "$(says 80 tcp) & nc -u -l -p 53 -e cat" >/dev/null
  local tcp udp; tcp=$(mac_port t-port 80); udp=$(mac_port t-port 53/udp)
  is "a published port" "$(hear 127.0.0.1 "$tcp")" "tcp"
  is "a published port for datagrams" "$(echo letter | nc -u -w 1 127.0.0.1 "$udp")" "letter"
  is "docker ps shows ports" "$(d ps --filter name=t-port --format '{{.Ports}}')" "127.0.0.1:$udp->53/udp, 127.0.0.1:$tcp->80/tcp"
  has "a port that's taken" "$(d run --name t-second -p 127.0.0.1:$tcp:80 $image true 2>&1; echo "status $?"; d rm t-second)" "port is already allocated"
  d stop -t 0 t-port >/dev/null
  is "a port is free again" "$(nc -z 127.0.0.1 "$tcp" 2>/dev/null; echo $?)" 1
  d rm t-port >/dev/null

  d run -d --name t-all -P --expose 80 $image $(says 80 all) >/dev/null
  tcp=$(mac_port t-all 80)
  is "docker run -P" "$(hear 127.0.0.1 "$tcp"; d port t-all | wc -l | tr -d ' ')" "all
2"
  is "IPv6 on this Mac" "$(hear ::1 "$tcp")" "all"
  d rm -f t-all >/dev/null

  d run -d --name t-again --restart always -p 127.0.0.1:18461:80 $image $(says 80 again) >/dev/null
  is "a port after a restart" "$(hear 127.0.0.1 18461; d restart -t 0 t-again; hear 127.0.0.1 18461)" "again
t-again
again"
  d rm -f t-again >/dev/null
  # Both ends say when they're done, and hear what the other still has to say.
  d run -d --name t-half -p 127.0.0.1::80 $image sh -c 'while :; do nc -l -p 80 -e sh -c "wc -c"; done' >/dev/null
  tcp=$(mac_port t-half 80); sleep 0.3
  is "an upload, and then an answer" "$(/usr/bin/python3 - "$tcp" <<'P'
import socket, sys
c = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 5)
c.sendall(b"x" * 5000000); c.shutdown(socket.SHUT_WR)
print(c.recv(99).decode().strip())
P
)" 5000000
  d rm -f t-half >/dev/null
  # Reading stops at a byte that was sent as urgent, but what's behind it has to arrive as well.
  d run -d --name t-urgent -p 127.0.0.1::80 $image nc -lk -p 80 -e cat >/dev/null
  tcp=$(mac_port t-urgent 80); sleep 0.3
  is "an urgent byte" "$(/usr/bin/python3 - "$tcp" <<'P'
import socket, sys
c = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 5)
c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
c.sendall(b"before, "); c.send(b"!", socket.MSG_OOB); c.sendall(b"after")
got = b""
while len(got) < 13: got += c.recv(99) or b"(the end)    "
print(got.decode())
P
)" "before, after"
  d rm -f t-urgent >/dev/null
}

names() {
  local server got
  is "names in /etc/hosts" "$(d run --rm -h box --add-host far:1.2.3.4 $image sh -c 'grep -v :: /etc/hosts | grep -v "box$"')" "127.0.0.1	localhost
1.2.3.4	far"
  is "where names are asked for" "$(d run --rm --dns 1.1.1.1 --dns-search a.test --dns-option ndots:3 $image grep '^[a-z]' /etc/resolv.conf)" "nameserver 1.1.1.1
search a.test
options ndots:3"
  is "names on the internet" "$(d run --rm $image nslookup -type=a one.one.one.one | grep -c 'Address: 1\.')" 2
  is "a name that nobody has" "$(d run --rm $image ping -c 1 nobody.invalid 2>&1)" "ping: bad address 'nobody.invalid'"
  is "a web page" "$(d run --rm $image wget -qO- http://example.com | grep -o '<title>.*</title>')" "<title>Example Domain</title>"
  is "a ping" "$(d run --rm $image ping -c 1 -W 5 1.1.1.1 | grep -o '1 packets received')" "1 packets received"
  (echo "from the Mac" | nc -l 127.0.0.1 18462 >/dev/null) &
  sleep 0.2
  is "this Mac" "$(d run --rm $image nc -w 2 host.docker.internal 18462)" "from the Mac"
  is "nobody listens on this Mac" "$(d run --rm $image wget -qO- http://host.docker.internal:18463 2>&1 | grep -o 'Connection refused')" "Connection refused"
  # The Mac has 16,384 ports for connections, and keeps each for 30 seconds if the one who connected is done first. This
  # server reads what it got when the container is long gone.
  /usr/bin/python3 - >"$HOME/heard" <<'P' &
import socket, threading, time
listener, whole = socket.create_server(("127.0.0.1", 18465), backlog=100), []
def hear(c):
    time.sleep(0.01); c.sendall(b"hi"); c.shutdown(socket.SHUT_WR); time.sleep(0.01)
    size = 0
    while part := c.recv(65536): size += len(part)
    whole.append(size)
listener.settimeout(20)
all = []
for _ in range(200):
    all.append(threading.Thread(target=hear, args=(listener.accept()[0],)))
    all[-1].start()
for t in all: t.join()
print(whole.count(50000), "whole")
P
  server=$!
  sleep 0.3
  got=$(d run --rm $image sh -c 'head -c 50000 /dev/zero >/f; for n in $(seq 200); do nc -w 2 host.docker.internal 18465 </f; done' | tr -d '\n' | wc -c | tr -d ' ')
  wait $server
  is "200 connections to this Mac" "$got $(cat "$HOME/heard")" "400 200 whole"
  is "they give their ports back" "$([ "$(netstat -anp tcp | grep -c '\.18465  *TIME_WAIT')" -lt 20 ] && echo yes)" "yes"
  d run -d --name t-link --expose 80 $image $(says 80 linked) >/dev/null
  is "docker run --link" "$(d run --rm --link t-link:db $image sh -c 'nc -w 2 db 80; grep -c "db .* t-link" /etc/hosts')" "linked
1"
  d network create t-links >/dev/null; d network connect t-links t-link
  is "a link on another network" "$(d run --rm --network t-links --link t-link:db $image nc -w 2 db 80; d run --rm --network t-links $image nc -w 2 db 80 2>&1)" "linked
nc: bad address 'db'"
  d rm -f t-link >/dev/null; d network rm t-links >/dev/null
  # Programs on the host's network listen on the Mac too, and find each other at localhost.
  d run -d --name t-host --network host $image $(says 18464 host) >/dev/null
  is "a port on the host's network" "$(until_is host nc -w 1 127.0.0.1 18464)" "host"
  is "localhost on the host's network" "$(d run --rm --network host $image nc -w 2 localhost 18464)" "host"
  has "a port that the host's network has" "$(d run --rm -p 18464:80 $image true 2>&1)" "Bind for 0.0.0.0:18464 failed: port is already allocated"
  d rm -f t-host >/dev/null
  is "the port is free again" "$(nc -w 1 127.0.0.1 18464 || echo free)" "free"
  is "docker run --network host" "$(d run --rm --network host $image wget -qO- http://example.com | grep -o '<title>.*</title>')" "<title>Example Domain</title>"
}
