# The programs that bench/run.sh runs inside each VM.
FROM alpine:3.25
RUN apk add --no-cache fio 7zip build-base linux-headers
COPY guest.c /src/
RUN gcc -O2 -static -pthread -o /usr/bin/bench-guest /src/guest.c && apk del build-base linux-headers
COPY guest.sh init.sh /
RUN chmod +x /guest.sh /init.sh
