# The tools that make the VM's two disks, and what goes on the first one besides our programs.
FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc
RUN apk add --no-cache e2fsprogs erofs-utils
# The system calls that Docker lets containers use. Apache-2.0.
ADD --checksum=sha256:3320527d4568265ac97a077609b1bfd4cfd0d789eeb9239b7e094b1526675406 \
  https://raw.githubusercontent.com/moby/profiles/8c7b0d245fcc96dcb12ded02e1c2a976933cda90/seccomp/default.json /root-disk/etc/seccomp.json
RUN cd /root-disk && mkdir -p bin data dev mac proc run sys tmp var/lib && ln -s /data var/lib/docker && chmod 644 etc/seccomp.json
