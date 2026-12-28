# Builds images, for docker.sh, which has the functions this uses.

# The first build downloads BuildKit, which can take a while.
b() { limit=180 d build "$@"; }

building() {
  local here=$HOME/build; mkdir -p "$here/src"; echo from the Mac >"$here/src/file"; echo secret >"$here/key"; echo no >"$here/src/ignored"
  printf 'key\nsrc/ignored\n' >"$here/.dockerignore"
  cat >"$here/Dockerfile" <<D
FROM $image AS first
ARG WHO=nobody
RUN --mount=type=cache,target=/cache echo x >>/cache/log
RUN --mount=type=cache,target=/cache wc -l </cache/log | tr -d ' ' >/count
RUN --mount=type=secret,id=key tr a-z A-Z </run/secrets/key >/loud
RUN mkdir /out && echo "for \$WHO" >/out/who && ln -s who /out/link
FROM scratch AS files
COPY --from=first /out /loud /
FROM $image
RUN adduser -D app
COPY --from=first --chown=app /out /out
COPY src /src
ENV A=b
WORKDIR /srv
USER app
LABEL made=here
CMD ["sh", "-c", "cat /out/link /src/file; ls /src; id -un; echo \$A \$PWD"]
D
  local got; got=$(b --progress plain --build-arg WHO=me --secret "id=key,src=$here/key" -t built "$here" 2>&1; echo "ended with $?")
  has "docker build" "$got" "ended with 0"
  is "what was built" "$(d run --rm built)" "for me
from the Mac
file
app
b /srv"
  is "building it again changes nothing" "$(b -q --build-arg WHO=me --secret "id=key,src=$here/key" -t built "$here")" "$(d image inspect built --format '{{.Id}}')"
  is "docker image ls" "$(d image ls --filter label=made=here --format '{{.Repository}}:{{.Tag}}')" "built:latest"
  is "docker build --output" "$(b -q --secret "id=key,src=$here/key" --target files -o "$here/out" "$here"; cat "$here/out/loud" "$here/out/link")" "
SECRET
for nobody"

  # Nobody else has the image that this one starts from.
  is "building on an image that was built" "$(printf 'FROM built\nRUN cat /out/who >/tmp/more\nCMD ["cat", "/tmp/more"]\n' | b -q -t more - >/dev/null; d run --rm more)" "for me"
  is "an image without a name" "$(d run --rm "$(printf 'FROM built\nCMD ["echo", "%s"]\n' nameless | b -q -)")" "nameless"
  got=$(printf "FROM $image\nRUN echo before; exit 3\n" | b --progress plain - 2>&1; echo "ended with $?")
  has "a build that fails" "$got" "did not complete successfully: exit code: 3"
  has "a build that fails, says so" "$got" "ended with 1"
  is "networks in a build" "$(printf "FROM $image\nRUN nslookup example.com >/dev/null && echo names >/a\nRUN --network=none ip route >>/a\nCMD [\"cat\", \"/a\"]\n" | b -q --no-cache -t net - >/dev/null; d run --rm net)" "names"
  is "a build that looks for our images" "$(printf "FROM $image\nRUN wget -qO- http://127.0.0.1:41/v2/ >/a || echo refused >/a\nCMD [\"cat\", \"/a\"]\n" | b -q --no-cache -t looks - >/dev/null; d run --rm looks)" "refused"
  is "an older Dockerfile syntax" "$(printf "# syntax=docker/dockerfile:1.4\nFROM $image\nRUN cat /etc/alpine-release >/a\nCMD [\"wc\", \"-l\", \"/a\"]\n" | b -q --no-cache -t older - >/dev/null; d run --rm older)" "1 /a"
  is "8 at once" "$(for n in $(seq 8); do printf "FROM $image\nRUN echo $n >/n\nCMD [\"cat\", \"/n\"]\n" | b -q -t "many$n" - >/dev/null & done; wait; for n in $(seq 8); do d run --rm "many$n"; done | tr '\n' ' ')" "1 2 3 4 5 6 7 8 "
  mkdir "$here/big"; head -c 80000000 /dev/urandom >"$here/big/file"; for n in $(seq 500); do echo "$n" >"$here/big/$n"; done
  is "a lot of files" "$(printf "FROM $image\nCOPY . /big\n" | b -q -t big -f - "$here/big" >/dev/null; d run --rm big sh -c 'ls /big | wc -l; sha256sum </big/file')" "501
$(shasum -a 256 <"$here/big/file")"
  got=$(printf "FROM $image\nRUN echo started; sleep 1000\n" >"$here/slow"; b --progress plain -f "$here/slow" "$here/src" >"$here/slow.log" 2>&1 & p=$!
    until_is started sh -c "grep -o 'started$' $here/slow.log" >/dev/null; pkill -TERM -f "docker-buildx.*$here/slow"; wait $p; tail -n 1 "$here/slow.log")
  has "giving up on a build" "$got" "context canceled"

  d run -d --name registry -p 127.0.0.1:5911:5000 registry:2 >/dev/null 2>&1
  has "docker build --push" "$(until_is "{}" curl -s http://localhost:5911/v2/ >/dev/null; printf 'FROM more\nRUN true\n' | b --progress plain -t localhost:5911/more --push - 2>&1)" "pushing manifest for localhost:5911/more:latest"
  is "building on what's in a registry" "$(d rmi localhost:5911/more >/dev/null; printf 'FROM localhost:5911/more\nRUN cat /tmp/more >/tmp/again\nCMD ["cat", "/tmp/again"]\n' | b -q -t again - >/dev/null; d run --rm again)" "for me"
  d rm -fv registry >/dev/null

  cat >"$here/compose.yaml" <<Y
services:
  one: { build: ., command: echo one }
  two:
    build:
      dockerfile_inline: |
        FROM built
        CMD echo two
Y
  is "docker compose up --build" "$(cd "$here" && COMPOSE_PROGRESS=quiet limit=60 d compose up --build --no-log-prefix 2>/dev/null | grep -v "exited\|Attaching" | sort; d compose -f "$here/compose.yaml" down >/dev/null 2>&1)" "one
two"
  is "docker system df knows the build cache" "$(d system df --format '{{.Type}} {{.TotalCount}} {{.Size}}' | grep -c 'Build Cache [1-9][0-9]* [1-9]')" 1
  classic "$here"
  has "docker buildx prune" "$(d buildx prune -af | tail -n 1)" "Total:"
  # BuildKit holds on to what a build that was given up used, for up to two minutes.
  is "nothing is left in the build cache" "$(d system df -v --format '{{json .BuildCache}}' | grep -c '"InUse":"false"')" 0
  has "nobody sees the builder" "$(d inspect vial-builder 2>&1)" "o such object: vial-builder"
}

# Building without BuildKit, as far as anyone can tell.
classic() {
  local got old=$1/classic; mkdir -p "$old"; echo here >"$old/file"
  printf "FROM $image\nARG WHO\nRUN echo hello \$WHO >/who; echo careful >&2\nCOPY file /\nCMD cat /who /file\n" >"$old/Dockerfile"
  c() { DOCKER_BUILDKIT=0 limit=60 d build "$@" 2>&1; }
  got=$(c --build-arg WHO=you -t classic "$old")
  has "the old way to build" "$got" "Step 2/3 : RUN echo hello you"
  has "what programs wrote" "$got" "careful"
  has "it says so" "$got" "Successfully tagged classic:latest"
  is "what the old way built" "$(d run --rm classic)" "hello you
here"
  has "the same again" "$(c --build-arg WHO=you -t classic "$old")" "Using cache"
  got=$(printf "FROM $image\nRUN exit 7\n" | c -; echo "ended with $?")
  has "the old way to fail" "$got" "The command '/bin/sh -c exit 7' returned a non-zero code: 7"
  has "with what the command returned" "$got" "ended with 7"
  has "a mistake in the Dockerfile" "$(printf 'FROM x\nNONSENSE\n' | c -)" "dockerfile parse error on line 2: unknown instruction: NONSENSE"
  has "docker builder prune" "$(DOCKER_BUILDKIT=0 d builder prune -f)" "Deleted build cache objects:"
}
