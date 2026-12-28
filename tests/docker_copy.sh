# Checks of `docker cp` and `docker export` for docker.sh, which has the functions they use. Docker gives
# the same answers.

# What an archive has: kind, rights, owner, size and name.
entries() { tar tvf - | awk '{print $1, $3 ":" $4, $5, $9, $10, $11, $12}' | sed 's/ *$//' | sort -k4; }

# The same with a container that runs, and one that did.
copying() { copying_with c-runs "sleep 1000" & copying_with c-ran true & copying_rest & wait; }

copying_with() {
  local c=$1 here; here=$(mktemp -d "$HOME/copy.XXXX")
  mkdir -p "$here/from/deep"; echo hello >"$here/from/a"; echo inner >"$here/from/deep/b"; ln -s a "$here/from/link"; chmod 4751 "$here/from/a"
  d run -d --name "$c" -v "$c:/vol" $image sh -c 'mkdir -p /data/sub; echo one > /data/one; ln /data/one /data/again; ln -s /data/sub /data/to-sub
    ln -s /nowhere /data/broken; mknod /data/null c 1 3; chown 12:34 /data/one; chmod 1777 /data/sub; echo kept > /vol/v; touch /data/sub/done; '"$2" >/dev/null
  until_is x d cp "$c:/data/sub/done" - >/dev/null
  [ "$2" = true ] && d wait "$c" >/dev/null
  is "$c: a file" "$(d cp "$c:/data/one" "$here/one" 2>/dev/null; cat "$here/one")" one
  is "$c: a folder" "$(d cp "$c:/data" - | entries)" "drwxr-xr-x 0:0 0 data/
-rw-r--r-- 12:34 4 data/again
lrwxrwxrwx 0:0 0 data/broken -> /nowhere
crw-r--r-- 0:0 1,3 data/null
hrw-r--r-- 12:34 0 data/one link to data/again
drwxrwxrwt 0:0 0 data/sub/
-rw-r--r-- 0:0 0 data/sub/done
lrwxrwxrwx 0:0 0 data/to-sub -> /data/sub"
  is "$c: where a link leads" "$(d cp -L "$c:/data/to-sub" "$here/sub" 2>/dev/null; ls "$here/sub")" "done"
  is "$c: a volume" "$(d cp "$c:/vol" - | entries | cut -d' ' -f4 | tr '\n' ' ')" "vol/ vol/v "
  has "$c: what isn't there" "$(d cp "$c:/data/nope" "$here/x" 2>&1)" "Could not find the file /data/nope in container $c"
  has "$c: a folder that isn't there" "$(d cp "$here/from/a" "$c:/nope/a" 2>&1)" "Could not find the file /nope in container $c"
  d cp -q "$here/from" "$c:/data/new"; d cp -q "$here/from/." "$c:/data/to-sub"; d cp -q "$here/from/a" "$c:/vol/a"
  tar czf - -C "$here/from" deep | d cp - "$c:/data"
  is "$c: what was copied into it" "$(d cp "$c:/data" - | entries | grep -e new -e sub/ -e deep -e ' data/$' | sed -E "s/$(id -u):$(id -g)/me/" | cut -d' ' -f1,2,4-)" "drwxr-xr-x 0:0 data/
drwxr-xr-x me data/deep/
-rw-r--r-- me data/deep/b
drwxr-xr-x me data/new/
-rwsr-x--x me data/new/a
drwxr-xr-x me data/new/deep/
-rw-r--r-- me data/new/deep/b
lrwxrwxrwx me data/new/link -> a
drwxrwxrwt 0:0 data/sub/
-rwsr-x--x me data/sub/a
drwxr-xr-x me data/sub/deep/
-rw-r--r-- me data/sub/deep/b
-rw-r--r-- 0:0 data/sub/done
lrwxrwxrwx me data/sub/link -> a"
  is "$c: what was copied into its volume" "$(d run --rm -v "$c:/v" $image cat /v/a)" hello
  has "$c: a folder in the place of a file" "$(d cp "$here/from" "$c:/data/one" 2>&1)" "cannot copy directory"
  has "$c: something that isn't an archive" "$(echo garbage | d cp - "$c:/data" 2>&1)" "unexpected EOF"
  # A good archive after a bad one goes over the same connection.
  is "$c: starting it finds everything" "$(d start "$c" >/dev/null; d cp "$c:/data/new/a" - | tar xOf -)" hello
  is "$c: docker export" "$(d export "$c" | tar tf - | grep -e ^data/new/ -e ^vol -e ^proc -e ^dev/null | tr '\n' ' ')" "data/new/ data/new/a data/new/deep/ data/new/deep/b data/new/link proc/ vol/ "
  d rm -fv "$c" >/dev/null; d volume rm "$c" >/dev/null
}

copying_rest() {
  local here; here=$(mktemp -d "$HOME/copy.XXXX"); echo hello >"$here/a"
  d create --name c-new -u 5:6 -w /work $image sh -c 'stat -c "%u:%g" /work/a; cat /work/b' >/dev/null
  is "a container that never ran" "$(d cp -qa "$here/a" c-new:/work/; d cp -q "$here/a" c-new:/work/b; d start -a c-new)" "5:6
hello"
  d run -d --name c-firm --read-only -v c-firm:/vol -v c-firm:/firm:ro $image sleep 1000 >/dev/null
  has "a root directory that can't change" "$(d cp "$here/a" c-firm:/etc/a 2>&1)" "container rootfs is marked read-only"
  has "a volume that can't change" "$(d cp "$here/a" c-firm:/firm/a 2>&1)" "mounted volume is marked read-only"
  is "its other volume" "$(d cp -q "$here/a" c-firm:/vol/a; d exec c-firm cat /firm/a)" hello
  # Big enough to need many parts, and to notice if one is missing.
  head -c 200000000 /dev/urandom >"$here/big"
  is "a big file there and back" "$(d cp -q "$here/big" c-firm:/vol/big; d cp -q c-firm:/vol/big "$here/back"; cmp "$here/big" "$here/back" && echo same)" same
  rm -f "$here/big" "$here/back"
  d rm -fv c-new c-firm >/dev/null; d volume rm c-firm >/dev/null
}
