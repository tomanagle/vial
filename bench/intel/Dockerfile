FROM --platform=linux/arm64 alpine:3.22 AS spawn
RUN apk add -q gcc musl-dev
COPY spawn.c /
RUN gcc -O2 -static -o /spawn /spawn.c

FROM debian:trixie-slim
SHELL ["bash", "-c"]
RUN apt-get -qq update && apt-get -qq install --no-install-recommends -y python3 nodejs gcc libc6-dev xz-utils git >/dev/null && rm -rf /var/lib/apt/lists/*
COPY *.py *.js *.c work.sh /b/
COPY --from=spawn /spawn /b/
RUN python3 /b/make.py && gcc -O2 -o /b/numbers /b/numbers.c -lm && gcc -O2 -o /b/small -x c - <<<'int main() { return 0; }' && printf '#include <stdio.h>\nint main() { puts("hello"); }\n' > /b/hello.c
