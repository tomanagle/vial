# What `docker` says about images and containers, and what it makes of them, for docker.sh, which has the
# functions this uses. Docker gives the same answers.

# Everything here has a label, because pruning would take what the other checks made.
committing() {
  d run --name c-app --label c=1 $image sh -c 'echo new >/etc/new; rm /etc/motd; mkdir -p /srv/a; echo 1 >/srv/a/b; ln /srv/a/b /srv/a/c; chown 5:6 /srv/a' >/dev/null
  is "docker diff" "$(d diff c-app | sort)" "A /etc/new
A /srv/a
A /srv/a/b
A /srv/a/c
C /etc
C /srv
D /etc/motd"
  has "docker commit" "$(d commit -a "Some One" -m "a message" -c 'CMD ["cat", "/etc/new"]' -c 'ENV A="1 2"' -c 'LABEL c=2' c-app c-image:1)" "sha256:"
  is "the image that it makes" "$(d run --rm c-image:1; d run --rm c-image:1 sh -c 'echo $A; ls /etc/motd 2>&1; ls -ln /srv/a | tail -1 | cut -c1-15 | tr -s " "; stat -c %u:%g /srv/a')" "new
1 2
ls: /etc/motd: No such file or directory
-rw-r--r-- 2
5:6"
  is "docker history" "$(d history --no-trunc --format '{{.Comment}}|{{.CreatedBy}}' c-image:1 | head -1)" "a message|sh -c echo new >/etc/new; rm /etc/motd; mkdir -p /srv/a; echo 1 >/srv/a/b; ln /srv/a/b /srv/a/c; chown 5:6 /srv/a"
  is "an unknown instruction" "$(d commit -c 'RUN x' c-app 2>&1)" "Error response from daemon: RUN is not a valid change command"

  d create --name c-old --label c=1 $image true >/dev/null
  is "filters of docker images" "$(d images --filter label=c=2 --format '{{.Repository}}'; d images --filter label=c=2 --filter before=$image --format '{{.Repository}}')" "c-image"
  has "an unknown filter" "$(d container prune -f --filter colour=red 2>&1)" "invalid filter 'colour'"
  is "docker container prune" "$(d container prune -f --filter label=c=1 --filter until=1h | tail -1; d container prune -f --filter label=c=1 | grep -c '^[0-9a-f]*$'; d ps -a --filter label=c=1 --format '{{.Names}}')" "Total reclaimed space: 0B
3"
  has "docker image prune" "$(d image prune -a -f --filter label=c=2)" "untagged: c-image:1"
  is "it's gone" "$(d images -q c-image)" ""
}

limits() {
  d run -d --name l-app --cpus 0.5 --memory 100m $image sh -c 'dd if=/dev/zero of=/file bs=1M count=3 2>/dev/null; while :; do :; done' >/dev/null
  # Half of one CPU is what it gets, but not in every half second.
  is "docker stats" "$(d stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}} {{.PIDs}}' l-app | sed -E 's/ [2-7][0-9]\.[0-9]+% [0-9.]+[KM]iB/ about half, some/')" "l-app about half, some / 100MiB 1"
  has "docker ps -s" "$(d ps -s --filter name=l-app --format '{{.Size}}')" "3.15MB (virtual "
  # There is no swap, except while a project sleeps.
  is "docker update" "$(d update --cpus 2 --memory 200m --memory-swap 300m --pids-limit 50 --restart on-failure:2 l-app; d exec l-app cat /sys/fs/cgroup/cpu.max /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory.swap.max /sys/fs/cgroup/pids.max; d inspect l-app --format '{{.HostConfig.NanoCpus}} {{.HostConfig.Memory}} {{.HostConfig.RestartPolicy.Name}}')" "l-app
200000 100000
209715200
0
50
2000000000 209715200 on-failure"
  has "limits that don't go together" "$(d update --cpu-period 100000 l-app 2>&1)" "Conflicting options"
  has "docker system df" "$(d system df --format '{{.Type}} {{.TotalCount}} {{.Active}}')" "Containers "
  has "docker system df -v" "$(d system df -v --format '{{range .Containers}}{{.Names}} {{.Size}}, {{end}}')" "l-app 3.15MB"
  d rm -f l-app >/dev/null
}

# Images on their way to other computers and back, as archives.
saving() {
  local at=$HOME/saving; mkdir -p "$at/old"
  echo one >"$at/a"
  d tag $image s-one:1; d tag $image s-one:2
  is "docker save" "$(d save -o "$at/one.tar" s-one; tar tf "$at/one.tar" | sed 's/[0-9a-f]\{64\}/CHECKSUM/'; tar xOf "$at/one.tar" manifest.json | grep -o '"RepoTags":[^]]*')" "blobs/
blobs/sha256/
blobs/sha256/CHECKSUM
blobs/sha256/CHECKSUM
blobs/sha256/CHECKSUM
index.json
manifest.json
oci-layout
\"RepoTags\":[\"s-one:1\",\"s-one:2\""
  is "docker load" "$(d rmi s-one:1 s-one:2 >/dev/null; d load -i "$at/one.tar"; d run --rm s-one:2 echo fine)" "Loaded image: s-one:1
Loaded image: s-one:2
fine"
  is "it's the same image again" "$(d image inspect s-one:1 --format '{{.Id}}')" "$(d image inspect $image --format '{{.Id}}')"
  # Docker made them like this until a few years ago.
  (cd "$at/old" && tar xf ../one.tar && config=$(grep -o '"Config":"[^"]*' manifest.json | cut -d'"' -f4) && layer=$(grep -o '"Layers":\["[^"]*' manifest.json | cut -d'"' -f4) &&
    mkdir first && mv "$layer" first/layer.tar && mv "$config" config.json &&
    echo '[{"Config":"config.json","RepoTags":["s-old:1"],"Layers":["first/layer.tar"]}]' >manifest.json && tar czf ../old.tar.gz manifest.json config.json first)
  is "an archive from an old Docker" "$(d load -q <"$at/old.tar.gz"; d run --rm s-old:1 echo fine)" "Loaded image: s-old:1
fine"
  is "archives that make no sense" "$(echo junk | d load 2>&1; tar cf - -C "$at" a | d load 2>&1; head -c 2000000 "$at/one.tar" | d load 2>&1)" "unexpected EOF
unrecognized image format
unexpected EOF"
  has "an image that isn't there" "$(d save s-none 2>&1)" "No such image: s-none:latest"

  d create --name s-app $image true >/dev/null; d export s-app >"$at/files.tar"; d rm s-app >/dev/null; gzip -k "$at/files.tar"
  has "docker import" "$(d import -m "my files" -c 'CMD ["echo", "in it"]' -c 'LABEL s=1' "$at/files.tar.gz" s-files)" "sha256:"
  is "the image that it makes" "$(d run --rm s-files; d history --format '{{.Comment}}' s-files; d image inspect s-files --format '{{len .RootFS.Layers}} {{.Config.Labels.s}}')" "in it
my files
1 1"
  d rmi s-one:1 s-one:2 s-old:1 s-files >/dev/null
}

pushing() {
  local at=$HOME/pushing to here
  mkdir -p "$at"
  echo 'me:$2y$05$OR3dUnZ4LlpTNsuhpYBG2e8LCDcwRILqgZo8.P7ItqVIoXEvaNpC.' >"$at/users"
  d run -d --name p-registry -p 127.0.0.1::5000 -v "$at/users:/users:ro" -e REGISTRY_AUTH=htpasswd -e REGISTRY_AUTH_HTPASSWD_REALM=r \
    -e REGISTRY_AUTH_HTPASSWD_PATH=/users registry:2 >/dev/null 2>&1
  to=localhost:$(d port p-registry 5000 | sed 's/.*://')
  until_is 401 curl -s -o "$at/none" -w '%{http_code}' "http://$to/v2/" >/dev/null
  # What it says about each layer, and the end.
  sent() { d push "$@" 2>&1 | grep -v 'Preparing\|Pushing' | sed "s/^[0-9a-f]\{12\}: //; s/$to/HERE/; s/sha256:.*/CHECKSUM/"; }
  # The command would put the password into the keychain.
  login() { curl -s --unix-socket "$(docker context inspect vial --format '{{.Endpoints.docker.Host}}' | sed 's#unix://##')" http://docker/auth -d "{\"username\":\"me\",\"password\":\"$1\",\"serveraddress\":\"$to\"}"; }

  d tag $image "$to/me/one:1"
  is "docker push without a password" "$(sent "$to/me/one:1")" "The push refers to repository [HERE/me/one]
push access denied for me/one, repository does not exist or may require 'docker login'"
  is "docker login" "$(login secret; login wrong)" '{"Status":"Login Succeeded","IdentityToken":""}{"message":"unauthorized: incorrect username or password"}'
  export DOCKER_AUTH_CONFIG="{\"auths\":{\"$to\":{\"auth\":\"bWU6c2VjcmV0\"}}}"
  is "docker push" "$(sent "$to/me/one:1")" "The push refers to repository [HERE/me/one]
Pushed
1: digest: CHECKSUM"
  is "pushing it again" "$(sent "$to/me/one:1" | sed -n 2p)" "Layer already exists"
  here=$(d image inspect "$to/me/one:1" --format '{{range .RepoDigests}}{{println .}}{{end}}' | grep "^$to/me/one@")
  is "the registry knows it by the same checksum" "$(d manifest inspect --insecure -v "$to/me/one:1" 2>/dev/null | grep -m1 -o 'sha256:[0-9a-f]*')" "${here#*@}"

  # A layer that nobody has yet, on top of one that the registry has in another repository.
  d run --name p-more $image sh -c 'head -c 3000000 /dev/urandom >/random; seq 300000 >/numbers; md5sum /random /numbers' >"$at/sums"
  d commit p-more "$to/me/two:1" >/dev/null; d rm p-more >/dev/null; d tag "$to/me/two:1" "$to/me/two:2"
  is "a layer from another repository" "$(sent "$to/me/two:1" | sort)" "1: digest: CHECKSUM
Mounted from me/one
Pushed
The push refers to repository [HERE/me/two]"
  is "all tags" "$(sent -a "$to/me/two" | grep -c 'Layer already exists\|digest')" 6
  d rmi "$to/me/two:1" "$to/me/two:2" >/dev/null
  is "what comes back" "$(d run --rm "$to/me/two:2" md5sum /random /numbers 2>/dev/null)" "$(cat "$at/sums")"
  is "a tag that isn't there" "$(sent "$to/me/two:3")" "The push refers to repository [HERE/me/two]
tag does not exist: HERE/me/two:3"
  d rm -fv p-registry >/dev/null
  has "a registry that isn't there" "$(sent "$to/me/two:2")" "could not reach HERE"
  # The build and multi-platform suites may still be using registry:2.
  d rmi "$to/me/one:1" "$to/me/two:2" >/dev/null
}
