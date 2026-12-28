# Checks of volumes and other mounts for docker.sh, which has the functions they use. Docker gives the
# same answers, except that it makes a volume even when it refuses to make the container.

# Everything about every file in a folder, as one number. Docker only keeps the times of files.
SUM='cd "$0" && find . | sort | while read -r f; do stat -c "%N %F %a %u:%g" "$f"; if [ -f "$f" ] && [ ! -L "$f" ]; then stat -c "%s %Y" "$f"; md5sum "$f"; fi; done | md5sum'

volumes() {
  is "docker volume create, ls and rm" "$(d volume create --label a=b t-list; d volume ls --filter label=a=b --format '{{.Name}} {{.Driver}} {{.Scope}}'; d volume rm t-list; d volume ls -q --filter name=t-list)" "t-list
t-list local local
t-list"
  d run --rm -v t-notes:/notes $image sh -c 'echo first > /notes/a' >/dev/null
  is "a volume stays" "$(d run --rm -v t-notes:/other $image cat /other/a)" "first"
  is "a volume to read" "$(d run --rm -v t-notes:/notes:ro $image sh -c 'cat /notes/a; echo x > /notes/a' 2>&1 | sort)" "first
sh: can't create /notes/a: Read-only file system"
  is "one in another" "$(d run --rm -v t-inner:/notes/sub -v t-notes:/notes $image sh -c 'touch /notes/sub/b; ls /notes /notes/sub' | tr '\n' ' ')" "/notes: a sub  /notes/sub: b "
  is "docker inspect" "$(d create --name t-shows -v t-notes:/notes:ro $image >/dev/null; d inspect t-shows --format '{{range .Mounts}}{{.Type}} {{.Name}} {{.Source}} {{.Destination}} {{.RW}}{{end}}'; d ps -a --filter volume=t-notes --format '{{.Names}} {{.Mounts}}')" "volume t-notes /var/lib/docker/volumes/t-notes/_data /notes false
t-shows t-notes"
  has "removing a volume in use" "$(d volume rm t-notes 2>&1)" "volume is in use"
  is "the volumes of another container" "$(d run --rm --volumes-from t-shows $image sh -c 'cat /notes/a; touch /notes/b 2>/dev/null; echo $?')" "first
1"
  d rm t-shows >/dev/null
  is "by its path" "$(d run --rm -v /var/lib/docker/volumes/t-notes/_data:/x $image cat /x/a)" "first"
  is "docker volume prune" "$(d volume create --label t=p t-unused; d volume prune -af --filter label=t=p)" "t-unused
Deleted Volumes:
t-unused

Total reclaimed space: 0B"
  d volume rm t-notes t-inner >/dev/null
}

# A new volume starts with what the image has there.
filling() {
  is "a new volume starts like the image" "$(d run --rm -v t-etc:/etc $image sh -c "$SUM" /etc/apk)$(d run --rm -v t-etc:/x $image sh -c "$SUM" /x/ssl)" "$(run sh -c "$SUM" /etc/apk)$(run sh -c "$SUM" /etc/ssl)"
  is "many files at once" "$(d run --rm -v t-usr:/usr $image true; d run --rm -v t-usr:/x $image sh -c "$SUM" /x)" "$(run sh -c "$SUM" /usr)"
  is "its owner and mode" "$(d run --rm -v t-tmp:/var/tmp $image true; d run --rm -v t-tmp:/x $image stat -c '%a %u' /x)" "1777 0"
  is "only when it's new" "$(d run --rm -v t-tmp:/etc/apk $image sh -c 'ls /etc/apk | wc -l')$(d run --rm -v t-none:/etc/apk:nocopy $image sh -c 'ls /etc/apk | wc -l')" "50"
  is "many containers that share a new volume" "$(for _ in $(seq 8); do d run --rm -v t-crowd:/etc $image sh -c "$SUM" /etc/apk & done | sort -u | wc -l | tr -d ' ')" "1"
  d volume rm t-etc t-usr t-tmp t-none t-crowd >/dev/null
}

nameless() {
  is "a volume without a name" "$(d create --name t-anon -v /data $image >/dev/null; d inspect t-anon --format '{{range .Mounts}}{{.Type}} {{len .Name}} {{.Destination}}{{end}}'; d rm -v t-anon)" "volume 64 /data
t-anon"
  d create --name t-anon -v /data $image >/dev/null
  local name; name=$(d inspect t-anon --format '{{(index .Mounts 0).Name}}')
  is "it stays, unless someone says so" "$(d rm t-anon; d volume ls -q --filter name="$name")" "t-anon
$name"
  d volume rm "$name" >/dev/null
  d run -d --rm --name t-anon -v /data $image sleep 1000 >/dev/null
  name=$(d inspect t-anon --format '{{(index .Mounts 0).Name}}')
  is "it goes with docker run --rm" "$(d volume ls -q --filter name="$name" | wc -l | tr -d ' '; d kill t-anon; until_is "" d volume ls -q --filter name="$name")" "1
t-anon"
}

mounts() {
  is "memory" "$(d run --rm --mount type=tmpfs,target=/m,tmpfs-size=1m,tmpfs-mode=700 $image sh -c 'df -k /m | tail -1 | tr -s " " | cut -d " " -f 1,2; stat -c %a /m')" "tmpfs 1024
700"
  is "a volume in memory" "$(d volume create -d local -o type=tmpfs -o device=tmpfs -o o=size=2m,uid=7,noexec t-quick; d run --rm -v t-quick:/m $image sh -c 'df -k /m | tail -1 | tr -s " " | cut -d " " -f 1,2; stat -c %u /m; touch /m/a'; d run --rm -v t-quick:/m $image ls /m; d volume rm t-quick)" "t-quick
tmpfs 2048
7
t-quick"
  is "an image" "$(d run --rm --mount type=image,source=$image,target=/i $image sh -c 'cat /i/etc/alpine-release; touch /i/x 2>&1')" "$(run cat /etc/alpine-release)
touch: /i/x: Read-only file system"
  is "a part of a volume" "$(d run --rm --mount type=volume,source=t-part,target=/etc $image ln -s / /etc/out; d run --rm --mount type=volume,source=t-part,target=/p,volume-subpath=apk $image sh -c 'ls /p | head -1')" "arch"
  has "a part that isn't there" "$(d run --rm --mount type=volume,source=t-part,target=/p,volume-subpath=nothing $image true 2>&1)" "no such file or directory"
  has "a part that leads out of the volume" "$(d run --rm --mount type=volume,source=t-part,target=/p,volume-subpath=out/data $image ls /p 2>&1)" "no such file or directory"
  d volume rm t-part >/dev/null
  is "Docker itself" "$(d run --rm -v /var/run/docker.sock:/var/run/docker.sock $image sh -c 'printf "GET /_ping HTTP/1.0\r\n\r\n" | nc local:/var/run/docker.sock 2>/dev/null | tail -1')" "OK"
  local at; at=$(own_folder image) || return
  cp -c build/empty.ext4 "$at/disk"
  is "a disk image" "$(for does in "echo inside >/m/a" "cat /m/a"; do d run --rm --privileged -v "$at:/w" $image sh -c "mkdir /m; mount -t ext4 -o loop /w/disk /m && $does; umount /m" 2>&1; done)" "inside"
  has "two at the same place" "$(d create -v t-x:/d --mount type=tmpfs,target=/d $image 2>&1)" "Duplicate mount point: /d"
  has "a wrong name" "$(d volume create 'a/b' 2>&1)" "includes invalid characters for a local volume name"
  is "nothing was made for those" "$(d volume ls -q --filter name=t-x)" ""
}
