# Checks of folders of the Mac in containers for docker.sh, which has the functions they use. OrbStack
# gives the same answers, except that a file that moves counts as deleted and new there.

# Makes an empty folder of the Mac for one of the parts below, and prints where it is.
own_folder() {
  local at="$PWD/build/test-files/${context:-vial}-$1"
  rm -rf "$at" && mkdir -p "$at" && echo "$at"
}

folders() {
  local at; at=$(own_folder folders) || return
  echo one >"$at/a"; mkdir "$at/sub"
  is "a folder of the Mac" "$(d run --rm -v "$at:/w" $image sh -c 'cat /w/a; echo two > /w/sub/b; mkdir /w/made; mv /w/a /w/made/c'; cat "$at/sub/b" "$at/made/c"; ls "$at")" "one
two
one
made
sub"
  is "one to read" "$(d run --rm -v "$at:/w:ro" $image sh -c 'cat /w/sub/b; echo x > /w/sub/b' 2>&1 | sort; cat "$at/sub/b")" "sh: can't create /w/sub/b: Read-only file system
two
two"
  is "a file of the Mac" "$(d run --rm -v "$at/sub/b:/etc/b" $image sh -c 'cat /etc/b; echo three > /etc/b'; cat "$at/sub/b")" "two
three"
  # Only root could make the first on a Mac, and the second would be part of what Vial keeps for itself.
  is "folders that only Linux has" "$(d run --rm -v /etc/t-app:/a -v /data/t-app:/b $image sh -c 'echo kept >/a/x; ls /b'; d run --rm -v /etc/t-app/:/a $image cat /a/x)" "kept"
  has "a folder of nobody" "$(d run --rm -v /Users/t-nobody/x:/x $image true 2>&1)" "error while creating mount source path '/Users/t-nobody/x': macOS doesn't allow that"
  is "they belong to whoever asks" "$(d run --rm -v "$at:/w" -u 1000:1000 $image sh -c 'touch /w/mine; stat -c "%u:%g" /w/mine /w/sub/b'; stat -f %Su "$at/mine")" "1000:1000
1000:1000
$(id -un)"
  is "modes, times and links" "$(d run --rm -v "$at:/w" -w /w $image sh -c 'chmod 751 mine; touch -d "2001-02-03 04:05:06" mine; ln -s sub/b link; ln mine second; cat link; stat -c "%a %h" second'; TZ=UTC stat -f '%Lp %l %Sm' -t %F "$at/mine"; readlink "$at/link")" "three
751 2
751 2 2001-02-03
sub/b"
  is "docker inspect of a folder" "$(d create --name t-folder -v "$at:/w" $image >/dev/null; d inspect t-folder --format '{{range .Mounts}}{{.Type}} {{.Source}} {{.Destination}} {{.RW}}{{end}}'; d rm t-folder)" "bind $at /w true
t-folder"
  is "a folder that isn't there yet" "$(d run --rm -v "$at/new/er:/w" $image touch /w/x; ls "$at/new/er")" "x"
  has "--mount wants it to be there" "$(d run --rm --mount "type=bind,source=$at/nothing,target=/w" $image true 2>&1)" "bind source path does not exist: "
  is "a volume in a folder" "$(d run --rm -v "$at:/w" -v t-inside:/w/modules $image sh -c 'touch /w/modules/x; ls /w/modules'; ls "$at/modules"; d volume rm t-inside)" "x
t-inside"
  is "names in every language" "$(touch "$at/new/größe 大小"; d run --rm -v "$at/new:/w" $image sh -c 'ls /w; touch "/w/ça va"'; ls "$at/new")" "er
größe 大小
er
größe 大小
ça va"
}

content() {
  local at; at=$(own_folder content) || return
  local all='find . -type f | LC_ALL=C sort | xargs cat'
  is "many small files" "$(d run --rm -v "$PWD/pkg:/w:ro" -w /w $image sh -c "$all | md5sum | cut -c 1-32")" "$(cd pkg && sh -c "$all" | md5 -q)"
  head -c 200000000 /dev/urandom >"$at/big"
  is "a big file" "$(d run --rm -v "$at:/w" -w /w $image sh -c 'md5sum big | cut -c 1-32; cp big copy'; md5 -q "$at/copy")" "$(md5 -q "$at/big")
$(md5 -q "$at/big")"
  echo waiting >"$at/word"
  d run -d --name t-looks -v "$at:/w" $image sh -c 'until grep -q go /w/word; do :; done; cat /w/word; echo gone > /w/word' >/dev/null
  sleep 0.5; echo "go on" >"$at/word"
  is "both see what the other one writes" "$(d wait t-looks; d logs t-looks; cat "$at/word"; d rm t-looks)" "0
go on
gone
t-looks"
  # A program on the Mac changes a file and keeps it open. The container then writes somewhere else in it, which
  # isn't a reason to think that everything it knows of the file is right.
  perl -e 'print "old", "x" x 99997' >"$at/shared"
  d run -d --name t-looks -v "$at:/w" $image sh -c 'exec 3<>/w/shared; dd bs=50000 count=1 <&3 >/dev/null 2>&1; cat /w/shared >/dev/null; touch /w/ready
    until [ -e /w/go ]; do :; done; printf here >&3; head -c 3 /w/shared; echo; touch /w/done' >/dev/null
  until_is yes sh -c "[ ! -e '$at/ready' ] || echo yes" >/dev/null
  is "what the Mac changes, after writing elsewhere" "$(perl -e 'open $f, "+<", "$ARGV[0]/shared"; syswrite $f, "new"; open $go, ">", "$ARGV[0]/go"; for (1 .. 500) { last if -e "$ARGV[0]/done"; select undef, undef, undef, 0.01 }' "$at"
    d wait t-looks; d logs t-looks; dd if="$at/shared" bs=1 skip=50000 count=4 2>/dev/null; echo; d rm t-looks)" "0
new
here
t-looks"
  # Both have a log open, and each adds its lines to the end.
  local lines='i=0; while [ $i -lt 20000 ]; do echo "$who $i is one of the lines, which have different lengths: $((i * i * i))"; i=$((i + 1)); done >>"$log"'
  d run -d --name t-adds -v "$at:/w" -e who=container -e log=/w/log $image sh -c "$lines" >/dev/null
  who=mac log="$at/log" bash -c "$lines"
  is "adding to a file at once" "$(d wait t-adds; for who in container mac; do who=$who log=/dev/stdout sh -c "$lines" | cmp - <(grep "^$who " "$at/log") && echo $who; done; wc -l <"$at/log" | tr -d ' '; d rm t-adds)" "0
container
mac
40000
t-adds"
}

# Linux deletes the names that it knows without looking again. Here everything has changed on the Mac since it looked.
deleting() {
  local at; at=$(own_folder deleting) || return
  mkdir "$at/d" "$at/d/file" "$at/d/filled" "$at/d/gone too" "$at/d/empty"; touch "$at/d/gone" "$at/d/other" "$at/d/folder" "$at/d/moved"
  d run -d --name t-deletes -v "$at:/w" $image sh -c 'exec 2>&1; cd /w/d; ls -lR >/dev/null; touch /w/ready; until [ -e /w/go ]; do :; done
    for f in gone other folder moved file; do unlink "$f" && echo "$f"; done; for f in "gone too" folder filled empty other; do rmdir "$f" && echo "$f"; done; ls' >/dev/null
  until_is yes sh -c "[ ! -e '$at/ready' ] || echo yes" >/dev/null
  (cd "$at/d" && rm gone other folder && echo new >other && mkdir folder && mv moved "to here" && rmdir file "gone too" && touch file filled/x)
  sleep 1.2; touch "$at/go"
  is "deleting what the Mac changed" "$(d wait t-deletes; d logs t-deletes 2>&1 | sed "s/.*'\\(.*\\)': /\\1: /"; ls "$at/d"; d rm t-deletes)" "0
gone: No such file or directory
other
folder: Is a directory
moved: No such file or directory
file
gone too: No such file or directory
folder
filled: Directory not empty
empty
other: No such file or directory
filled
to here
filled
to here
t-deletes"
}

# What a container saves is on the drive when it hears that it is. New names only get there by themselves after
# a while, so if one is there before anyone saved it, that round says nothing. OrbStack does nothing for `sync`.
syncing() {
  make_memory_disk vial-docker-saving 300
  local at=$(memory_disk_path vial-docker-saving) drive name how before got; drive=/dev/r$(diskutil info -plist $at | plutil -extract APFSPhysicalStores.0.APFSPhysicalStore raw -)
  d run -d --name t-saves -v $at:/w $image sleep 100 >/dev/null
  on_drive() { perl -e 'open $f, "<:raw", $ARGV[0] or die; while (sysread $f, $_, 1 << 23) { if (index($_, $ARGV[1]) >= 0) { print "there"; exit } } print "not there"' "$drive" "$1"; }
  for how in "fsync /w" "fsync /w/file" sync; do
    for round in 1 2 3; do
      name="saved-$round-$RANDOM$RANDOM$RANDOM"; before="not there"
      if [ "$how" = "fsync /w/file" ]; then d exec t-saves sh -c "echo $name >/w/file; $how"; else
        d exec t-saves touch "/w/$name"; before=$(on_drive "$name"); d exec t-saves $how
      fi
      got=$(on_drive "$name"); [ "$before" = there ] || break
    done
    is "$how" "$before, $got" "not there, there"
  done
  d rm -f t-saves >/dev/null; remove_memory_disk vial-docker-saving
}

# Whoever changes files and then starts something expects it to see them. Linux may know the files from shortly before.
right_away() {
  local at how port n wrong got look='cd /w; stat -c %s changes; cat changes; for f in goes sub comes; do [ -e $f ] && echo $f; done; true'
  at=$(own_folder right-away) || return
  mkdir "$at/kept"
  for how in "docker run" "docker exec" "a connection"; do
    wrong=0
    # While a container uses the folder, Linux hears of what happens there, but a bit later.
    if [ "$how" = "docker exec" ]; then
      d run -d --name t-near -p 127.0.0.1::80 -v "$at:/w" -v t-kept:/w/kept $image nc -lk -p 80 -e sh -c "$look" >/dev/null
      d exec t-near touch /w/kept/x
      port=$(mac_port t-near 80)
    fi
    look() {
      case $how in
        "docker run") d run --rm -v "$at:/w" $image sh -c "$look";;
        "docker exec") d exec t-near sh -c "$look";;
        *) nc -w 5 127.0.0.1 "$port" </dev/null;;
      esac
    }
    for n in 1 2 3 4 5 6 7 8; do
      echo old >"$at/changes"; echo x >"$at/goes"; mkdir "$at/sub"
      look >/dev/null
      echo "new and longer" >"$at/changes"; echo x >"$at/comes"; rmdir "$at/sub"; rm "$at/goes"
      got=$(look 2>&1); [ "$got" = "15
new and longer
comes" ] || { wrong=$((wrong + 1)); echo "$got" >"$at/../${context:-vial}-right-away.wrong"; }
      rm "$at/comes"
    done
    is "$how right after a change" "$wrong wrong" "0 wrong"
  done
  # Looking again mustn't take away what a container has mounted in the folder.
  is "a volume in it stays" "$(d run --rm -v "$at:/w" $image ls /w/kept; d exec t-near ls /w/kept)" "x"
  d rm -f t-near >/dev/null; d volume rm t-kept >/dev/null
}

# macOS can't open the files of such a disk by number, so Vial has to remember where they are. Linux keeps what it knows
# of files when a folder around them is renamed. On these, macOS keeps a file `._name` next to each other one.
# It deletes that one along with the other.
usb_stick() {
  make_memory_disk VIALTEST 64 ExFAT
  local at=$(memory_disk_path VIALTEST)
  is "renaming on an exFAT disk" "$(d run --rm -v $at:/w $image sh -c 'exec 2>&1; cd /w; mkdir -p a/b ab; echo one >a/b/file; echo two >a/other; echo three >ab/file
    exec 3>>a/b/file; cat a/b/file a/other ab/file; mv a c; cat c/b/file c/other ab/file; echo more >&3; echo again >>c/b/file; mv c/b d; mv d/file "d/a file"; mv ab a; cat "d/a file" a/file
    mkdir many; i=0; while [ $i -lt 300 ]; do echo $i >many/$i; i=$((i + 1)); done; mv many c/lots; i=0; while [ $i -lt 300 ]; do [ "$(cat c/lots/$i)" = $i ] || echo "$i is wrong"; i=$((i + 1)); done
    mv c/lots/7 c/lots/8; cat c/lots/8; ls -Al c/lots >/dev/null; rm -rf c/lots; ls -R')
$(cd $at && cat "d/a file" && find a c d ! -name "._*" | sort)" "one
two
three
one
two
three
one
more
again
three
7
.:
a
c
d

./a:
file

./c:
other

./d:
a file
one
more
again
a
a/file
c
c/other
d
d/a file"
  remove_memory_disk VIALTEST
}

# Programs that wait for changes, such as development servers, hear of what the Mac does.
editor_event() { d logs t-editor | awk -v event="$1" '$1 == event { print $1; exit }'; }
events() {
  local at; at=$(own_folder events) || return
  d run -d --name t-hears -v "$at:/w" $image inotifyd - /w:nmydwe >/dev/null
  sleep 0.7
  local does
  for does in 'echo a >"$at/new"' 'echo b >>"$at/new"' 'chmod 700 "$at/new"' 'mv "$at/new" "$at/old"' 'rm "$at/old"' 'mkdir "$at/folder"'; do eval "$does"; sleep 0.3; done
  is "changes on the Mac" "$(d logs t-hears | awk '{ print $1, $3 }' | grep -v "w new"; d rm -f t-hears)" "n new
e new
m new
y old
d old
n folder
t-hears"

  # Editors save by renaming a new file over the old one. A watch on the
  # original inode must hear that it lost a link, including when another remains.
  local n
  for n in 1 2; do
    echo old >"$at/code"
    if [ "$n" = 2 ]; then ln "$at/code" "$at/other"; fi
    d run -d --name t-editor -v "$at:/w:ro" $image inotifyd - /w/code:ec >/dev/null
    sleep 0.5
    echo saved >"$at/next" && mv "$at/next" "$at/code"
    is "atomic save with $n link(s)" "$(until_is e editor_event e)" e
    if [ "$n" = 2 ]; then
      echo more >>"$at/other"
      is "the original watch still follows the hard link" "$(until_is c editor_event c)" c
    fi
    d rm -f t-editor >/dev/null
  done
}
