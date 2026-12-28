#!/bin/bash
. "$(dirname "$0")/lab.sh"
d network create --ipv6 --subnet fd71:abcd::/64 --subnet 10.44.0.0/24 mixed
d network inspect mixed --format '{{.EnableIPv6}} {{len .IPAM.Config}}' | grep -x 'true 2'
d run -d --network mixed --name web --ip6 fd71:abcd::2 --restart always alpine:3.22 sleep 600
ping_web() {
  test "$(d inspect --format '{{.NetworkSettings.Networks.mixed.GlobalIPv6Address}}' web)" = fd71:abcd::2
  d run --rm --network mixed alpine:3.22 sh -ec '
    ip -6 addr show dev eth0
    ping -6 -c 1 -W 3 fd71:abcd::2
    ping -6 -c 1 -W 3 web
    ping -4 -c 1 -W 3 web'
}
ping_web
d stop -t 1 web
d inspect web | python3 -c 'import json,sys; assert not json.load(sys.stdin)[0]["NetworkSettings"]["Networks"]["mixed"].get("GlobalIPv6Address")'
d run -d --name peer --network mixed alpine:3.22 sleep 300
d start web
ping_web
d rm -f peer
if d run --rm --network mixed --ip6 fd71:abcd::2 alpine:3.22 true; then exit 1; fi
if d run --rm --network mixed --ip6 fd75::1 alpine:3.22 true; then exit 1; fi
if d network create --subnet 10.55.0.0/24 --subnet 10.56.0.0/24 double; then exit 1; fi
if d network create --ipv6 --subnet fd71:abcd::/64 overlap; then exit 1; fi
d network create --ipv6 automatic
d network connect automatic web
d run --rm --network automatic alpine:3.22 ping -6 -c 1 -W 3 web
d network disconnect automatic web
"$vial" stop
start_lab
ping_web
d rm -f web
echo "ok: dual-stack DNS and connectivity after restart"
