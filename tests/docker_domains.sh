# Local domains: `NAME.vial.local` leads to a container, from programs on this Mac and in containers. The tests use other
# ports than 80 and 443, so they don't get in anyone's way. Part of tests/docker.sh.

# A web server that says who it is, what was asked for, and what we add to it.
serve='read -r a; h=; while read -r l; do l=${l%?}; [ -n "$l" ] || break; case $l in x-*) h="$h $l";; esac; done; b="$(hostname) ${a%?}$h"; printf "HTTP/1.1 200 OK\r\ncontent-length: ${#b}\r\nconnection: close\r\n\r\n$b"'
web() { local name=$1 port=$2; shift 2; d run -d --name "$name" --hostname "$name" "$@" $image nc -lk -p "$port" -e sh -c "$serve" >/dev/null; }
get() { curl -sS -m 10 --cacert "$HOME/.vial/domains/ca.pem" "$@" 2>&1; }

domains() {
  local http=18080 https=18443 lan
  web d-web 80
  is "a container's name in a browser" "$(get http://d-web.vial.local:$http/some/page)" "d-web GET /some/page HTTP/1.1 x-forwarded-for: 127.0.0.1 x-forwarded-proto: http"
  get -k https://d-web.vial.local:$https/ >/dev/null
  is "the same with https" "$(get https://d-web.vial.local:$https/)" "d-web GET / HTTP/1.1 x-forwarded-for: 127.0.0.1 x-forwarded-proto: https"
  is "names below it" "$(get https://api.d-web.vial.local:$https/ --connect-to "::127.0.0.1:")" "d-web GET / HTTP/1.1 x-forwarded-for: 127.0.0.1 x-forwarded-proto: https"
  is "who can read the key" "$(stat -f %Sp "$HOME/.vial/domains" "$HOME/.vial/domains/ca.key")" "drwx------
-rw-------"
  web d-shop-api-1 3000 --label com.docker.compose.project=d-shop --label com.docker.compose.service=api
  web d_my_app 9000 --expose 9000 --label dev.vial.domains=d-app.local,other.d-app.local
  d run -d --name d-ports --hostname d-ports --label dev.vial.http-port=81 $image sh -c "nc -lk -p 80 -e echo wrong & exec nc -lk -p 81 -e sh -c '$serve'" >/dev/null
  is "names from Compose, and more of them" "$(for n in api.d-shop d-my-app d_my_app; do get http://$n.vial.local:$http/ | cut -d ' ' -f 1; done; for n in d-app other.d-app; do get http://$n.local:$http/ | cut -d ' ' -f 1; done; get http://d-ports.vial.local:$http/ | cut -d ' ' -f 1)" "d-shop-api-1
d_my_app
d_my_app
d_my_app
d_my_app
d-ports"
  d run -d --name d-late --hostname d-late $image sh -c "sleep 1; exec nc -lk -p 8000 -e sh -c '$serve'" >/dev/null
  is "one that takes a while to start" "$(get http://d-late.vial.local:$http/ | cut -d ' ' -f 1)" "d-late"
  d run -d --name d-shy $image nc -lk -s 127.0.0.1 -p 3000 -e true >/dev/null
  has "one that only listens to itself" "$(get http://d-shy.vial.local:$http/)" "port 3000 in d-shy only listens on 127.0.0.1"
  is "from another container" "$(run wget -qO- http://d-web.vial.local:$http/ | cut -d ' ' -f 1-3)" "d-web GET /"
  web d-host 18999 --network host
  web d-other 18998 --network host
  is "each host-network domain reaches its own server" "$(for name in d-host d-other; do get "http://$name.vial.local:$http/" | cut -d ' ' -f 1-3; done)" "d-host GET /
d-other GET /"
  has "vial domains" "$("$vial" domains | tr -s ' ')" "api.d-shop.vial.local d-shop-api-1 port 3000"
  # The app only makes links of names that lead to something that a browser can show.
  d run -d --name d-sql $image nc -lk -p 5432 -e true >/dev/null
  local all; all=$(curl -s --unix-socket "$HOME/.vial/run/docker.sock" http://vial/vial/domains)
  has "a name that browsers can open" "$all" '"Name":"d-web.vial.local","Container":"d-web","Port":80,"Why":"","Web":true'
  is "one of a database" "$(echo "$all" | grep -o '"Name":"d-sql.vial.local"[^}]*' | grep -o '"Web":.*')" '"Web":false'
  # The Mac's own address stands for other computers here. They can't reach anything by name. We hang up at once, and how
  # far curl got by then decides if it could not connect (7), send (55) or receive (56).
  lan=$(for i in en0 en1 en2 en3 en4 en5 en6 en7 en8; do ipconfig getifaddr $i && break; done)
  [ -z "$lan" ] || is "other computers" "$(status get --resolve d-web.vial.local:$http:$lan http://d-web.vial.local:$http/ | sed -E 's/^(7|55|56)$/hung up/')" "hung up"
  # A container that publishes the port gets everything that isn't for a name.
  web d-front 80 -p $http:80
  is "a container that publishes the port" "$(get http://localhost:$http/a; echo; get http://d-web.vial.local:$http/b | cut -d ' ' -f 1-3; [ -z "$lan" ] || get http://$lan:$http/c)" "d-front GET /a HTTP/1.1
d-web GET /b${lan:+
d-front GET /c HTTP/1.1}"
  has "two can't" "$(d run --rm -p $http:80 $image true 2>&1)" "Bind for 0.0.0.0:$http failed: port is already allocated"
  d rm -f d-front >/dev/null
  is "after it's gone" "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:$http/)" 404
  pkill -P "$(test_vm_pid)" -x domains || say FAILED "stopping the test domain service"
  sleep 1.5
  is "after the program for domains crashed" "$(get http://d-web.vial.local:$http/ | cut -d ' ' -f 1)" "d-web"
  "$vial" sleep d-web >/dev/null
  is "a project that sleeps" "$("$vial" status | grep -c 'Asleep.*d-web'; get http://d-web.vial.local:$http/ | cut -d ' ' -f 1)" "1
d-web"
  d rm -f d-web d-shop-api-1 d_my_app d-ports d-late d-shy d-sql d-host d-other >/dev/null
  is "nobody has a name any more" "$("$vial" domains | grep -c '^d[-_]')" 0
}
