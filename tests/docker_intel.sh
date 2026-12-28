# Runs and builds images for Intel CPUs, for docker.sh, which has the functions this uses.

intel() {
  # No other check uses this image, so nobody else can have fetched a version of it.
  local i=alpine:3.19 on="--platform linux/amd64" here=$HOME/intel got; mkdir -p "$here"
  is "a program for Intel" "$(limit=60 d run --rm $on $i sh -c 'uname -m; cat /etc/apk/arch; cat /proc/self/comm; readlink /proc/self/exe' 2>/dev/null)" "x86_64
x86_64
cat
/bin/busybox"
  # Now that we have a version, that's what others use as well, until someone gets the right one.
  has "without saying which" "$(d run --rm $i uname -m 2>&1)" "The requested image's platform (linux/amd64) does not match the detected host platform (linux/arm64/v8) and no specific platform was requested"
  is "getting our own version" "$(d pull -q --platform linux/arm64 $i; d run --rm $i uname -m; d run --rm $on $i uname -m)" "docker.io/library/$i
aarch64
x86_64"
  is "an image with two versions" "$(d image inspect $i --format '{{.Architecture}}') $(d image inspect $on $i --format '{{.Architecture}}') $(d images -q $i | wc -l | tr -d ' ')" "arm64 amd64 1"
  is "a program for older Intel CPUs" "$(limit=60 d run --rm --platform linux/386 i386/$i sh -c 'cat /etc/apk/arch; echo $((6 * 7)); echo a | sha256sum | cut -c1-8' 2>/dev/null)" "x86
42
87428fc5"
  has "a program that can't run here" "$(limit=60 d run --rm --platform linux/s390x $i true 2>&1)" "exec format error"
  has "a version that we don't have" "$(d run --rm --pull never --platform linux/ppc64le $i true 2>&1)" "does not provide the specified platform (linux/ppc64le)"

  d run -d --name intel $on -u 1000 --read-only --cap-drop ALL --security-opt no-new-privileges -m 64m --health-cmd 'test -r /proc/1/status' --health-interval 0.1s $i sleep 1000 >/dev/null
  is "a container with few rights" "$(d exec intel sh -c 'id -u; touch /x 2>&1; arch'; until_is healthy d inspect intel --format '{{.State.Health.Status}}')" "1000
touch: /x: Read-only file system
x86_64
healthy"
  has "docker top of it" "$(d top intel)" "sleep 1000"
  d rm -f intel >/dev/null
  # The child of a child must not keep its caller waiting.
  is "a time limit" "$(d run --rm $on $i sh -c 's=$(date +%s); timeout 9 true; echo $? $(($(date +%s) - s < 5))')" "0 1"
  printf '#!/s2 a b\n' >"$here/s1"; printf '#!/bin/echo\n' >"$here/s2"; echo 'echo "$@"' >"$here/s3"; chmod +x "$here/s1" "$here/s2"
  is "scripts" "$(d run --rm $on -v "$here/s1:/s1" -v "$here/s2:/s2" -v "$here/s3:/s3" $i sh -c 'exec 2>&1; /s1 c; /s3; echo $?')" "/s2 a b /s1 c
sh: /s3: Permission denied
126"

  # These are names of settings of the translator, which looked for them in the current folder.
  is "files that look like settings" "$(d run --rm $on -w /x $i sh -c 'echo hello | tee ThunksDB.json echo.json >/dev/null; busybox echo ran')" "ran"

  # This also tries a compiler. The programs do what is hard to translate.
  got=$(printf "FROM $i\nRUN apk add -q gcc musl-dev linux-headers\nCOPY *.c /\nRUN gcc -O2 -o /signals /signals.c && gcc -O2 -o /changed_code /changed_code.c && gcc -O2 -o /memory /memory.c && gcc -O2 -pthread -o /replaced_code /replaced_code.c && for n in 42 43; do gcc -O2 -static -Wl,--build-id=none -DANSWER=\$n -o /answer\$n /answer.c; done\n" | b --progress plain $on -t intel -f - tests/intel 2>&1; echo "ended with $?")
  has "a build for Intel" "$got" "ended with 0"
  is "signals" "$(d run --rm $on intel sh -c 'for n in 1 2 3 4; do /signals 0.5 & done; wait')" "ok
ok
ok
ok"
  is "code that changes" "$(d run --rm $on intel /changed_code)" "ok"
  is "code that others replace" "$(d run --rm $on intel /replaced_code 3)" "ok"
  is "mapping and unmapping memory" "$(d run --rm $on intel /memory)" "ok"
  kept_translations
}

# What an Intel program needs is translated once, and the next starts find it. That can't depend on what containers
# say, and they can't change it. FEX compares translations with new ones if a setting asks for it, and stops the
# program if they differ.
kept_translations() {
  local on="--platform linux/amd64 -v kept:/k" n
  printf 'FROM alpine:3.22\nRUN apk add -q gcc musl-dev linux-headers\nCOPY kept.c /\nRUN gcc -O2 -Wall -o /kept /kept.c\n' | b -q -t kept -f - tests/intel >/dev/null
  d run --rm $on intel sh -c 'cp /answer42 /k/answer; cp /answer43 /k/other'
  for n in 1 2 3; do d run --rm $on intel /k/answer >/dev/null; done
  is "translations that nobody can change" "$(until_is ok d run --rm -v kept:/k kept /kept open /k/answer; d run --rm --privileged -e PRIVILEGED=1 -v kept:/k kept /kept open /k/answer)" "ok
ok"
  is "using them" "$(d run --rm $on -e FEX_CHECKTRANSLATIONS=1 intel /k/answer 2>&1)" "42"
  # The file looks the same from outside, but has other code. Both times, there are translations for what it was.
  is "a program that was replaced" "$(d run --rm $on intel sh -c 'touch -r /k/answer /same; for n in other answer; do cat /k/$n >/$n; done; for n in other answer; do cat /$n >/k/answer; touch -r /same /k/answer; /k/answer; done'; d run --rm -v kept:/k kept /kept open /k/answer)" "43
42
ok"
  is "a program that one container replaced" "$(for n in 1 2 3; do d run --rm $on intel /answer42; done; d run --rm $on intel sh -c 'cat /answer43 >/answer42; for n in 1 2 3; do /answer42; done'; d run --rm $on intel /answer42)" "42
42
42
43
43
43
42"
  is "wishes that make no sense" "$(d run --rm -v kept:/k kept /kept want /k/answer 20000; sleep 1; for n in 1 2 3; do d run --rm $on -e FEX_CHECKTRANSLATIONS=1 intel /k/answer 2>&1; done)" "ok
42
42
42"
  is "a compiler with them" "$(d run --rm $on -e FEX_CHECKTRANSLATIONS=1 intel sh -c 'for n in 1 2 3 4; do gcc -O2 -static -Wl,--build-id=none -DANSWER=42 -o /new /answer.c && cmp /new /answer42 && /new; sleep 1; done' 2>&1)" "42
42
42
42"
  is "a program with an odd argument" "$(d run --rm $on intel /bin/echo --vial-translate)" "--vial-translate"
  d volume rm kept >/dev/null
}

# Images for several kinds of computers at once.
versions() {
  local i=alpine:3.18 here=$HOME/versions both=linux/amd64,linux/arm64 to; mkdir -p "$here"
  d run -d --name v-registry -p 127.0.0.1::5000 registry:2 >/dev/null 2>&1
  to=localhost:$(d port v-registry 5000 | sed 's/.*://'); until_is "{}" curl -s "http://$to/v2/" >/dev/null
  has "a build for two platforms" "$(printf "FROM $i\nARG TARGETARCH\nRUN echo \$TARGETARCH \$(uname -m) >/a\nCMD [\"cat\", \"/a\"]\n" | b --progress plain --platform $both -t "$to/two" --push - 2>&1)" "pushing manifest for $to/two:latest"
  is "both are there" "$(for p in amd64 arm64; do d run --rm --platform linux/$p "$to/two" 2>/dev/null; done)" "amd64 x86_64
arm64 aarch64"
  is "docker save and load of one" "$(d save --platform linux/amd64 -o "$here/one.tar" "$to/two"; d rmi "$to/two" >/dev/null; d load -q -i "$here/one.tar"; d run --rm "$to/two" 2>/dev/null)" "Loaded image: $to/two:latest
amd64 x86_64"
  has "removing one needs --force" "$(for p in amd64 arm64; do d pull -q --platform linux/$p "$to/two" >/dev/null; done; d rmi --platform linux/amd64 "$to/two" 2>&1)" "Use --force to force delete"
  is "removing one" "$(d rmi --force --platform linux/amd64 "$to/two" >/dev/null; d run --rm --pull never --platform linux/amd64 "$to/two" 2>/dev/null; d run --rm "$to/two")" "arm64 aarch64"
  # Only the one for ARM is here now.
  is "building on the other one" "$(printf "FROM --platform=linux/amd64 $to/two\nRUN cat /a >/b\nCMD [\"cat\", \"/b\"]\n" | b -q -t v-other - >/dev/null; d run --rm v-other 2>/dev/null)" "amd64 x86_64"
  printf 'services:\n  a:\n    image: %s\n    platform: linux/amd64\n    command: uname -m\n' $i >"$here/compose.yaml"
  has "a platform in Compose" "$(limit=60 d compose --project-name versions -f "$here/compose.yaml" up 2>&1; d compose --project-name versions -f "$here/compose.yaml" down 2>&1)" "x86_64"
  d rm -fv v-registry >/dev/null
}
