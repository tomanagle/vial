# The C library and startup files that Blood links Linux programs against.
# `make sysroot` exports the last stage to build/sysroot.
FROM alpine:3.25 AS files
RUN apk add --no-cache gcc libgcc-static linux-headers musl-dev
RUN set -eu; \
    lib=/out/usr/lib/aarch64-linux-musl; gcc=/usr/lib/gcc/aarch64-alpine-linux-musl; \
    mkdir -p "$lib"; \
    cp /usr/lib/*crt1.o /usr/lib/crti.o /usr/lib/crtn.o /usr/lib/lib*.a "$lib/"; \
    cp "$gcc"/*/crt*.o "$gcc"/*/libgcc*.a "$lib/"; \
    cp -R /usr/include /out/usr/include; \
    apk list --installed 2>/dev/null | grep -E '^(musl|gcc|libgcc|linux-headers)' > /out/VERSIONS

FROM scratch
COPY --from=files /out /
