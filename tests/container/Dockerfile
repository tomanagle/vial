# The disk of a test machine: Alpine with an unpacked Alpine image to run containers from, and the
# two usual runtimes to compare ours with.
FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc AS image

FROM image AS probe
RUN apk add --no-cache build-base
COPY probe.c /
RUN gcc -O2 -Wall -static -o /probe /probe.c

FROM image AS machine
RUN apk add --no-cache jq runc crun
# The system calls that Docker lets containers use.
ADD --checksum=sha256:3320527d4568265ac97a077609b1bfd4cfd0d789eeb9239b7e094b1526675406 \
  https://raw.githubusercontent.com/moby/profiles/8c7b0d245fcc96dcb12ded02e1c2a976933cda90/seccomp/default.json /docker-seccomp.json
COPY --from=image / /image
COPY --from=probe /probe /image/bin/probe

FROM image
RUN apk add --no-cache e2fsprogs
COPY --from=machine / /machine
