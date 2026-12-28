# The Mac's graphics chip in containers: who gets it, whether it computes right, and what's left when things go wrong.
# Part of tests/docker.sh.

compute() { d run --rm --gpus all "${@:4}" t-graphics check /mix.spv "$1" "$2" "$3" 2>&1 | tail -1; }
# The processes on the Mac that do it. The first one starts the others.
helpers() { pgrep -P "$(pgrep -f "viald boot .*$HOME/.vial/data.img" | head -1)" -f virgl_render_server; }
workers() { for p in $(helpers); do pgrep -P "$p"; done; }

graphics() {
  is "every device in a folder" "$(d run --rm --device /dev/dri $image ls /dev/dri; d run --rm --device /dev/dri:/dev/gpu $image ls /dev/gpu)" "card0
renderD128
card0
renderD128"
  is "--gpus all" "$(d run --rm --gpus all $image ls /dev/dri; run ls /dev/dri 2>&1)" "card0
renderD128
ls: /dev/dri: No such file or directory"
  has "a card for CUDA" "$(d run --rm --gpus driver=nvidia $image true 2>&1)" 'could not select device driver "nvidia" with capabilities: [[gpu]]'
  has "more cards than there are" "$(d run --rm --gpus 2 $image true 2>&1)" "there is only one GPU, not 2"
  is "a device that may only be read" "$(d run --rm --device /dev/fuse:/dev/fuse:r $image sh -c '(: </dev/fuse) && echo read; (: >/dev/fuse) 2>&1' | sed 's/.*: //')" "read
Operation not permitted"

  b -q -t t-graphics tests/graphics >/dev/null 2>&1
  is "it computes right" "$(compute 64 5 2)" "right: 64 MB, 5 rounds, 2 threads"
  is "for others than root" "$(compute 1 2 1 -u 1000)" "right: 1 MB, 2 rounds, 1 threads"
  is "for many at once" "$(for _ in 1 2 3 4 5 6; do compute 8 10 2 & done; wait)" "$(for _ in 1 2 3 4 5 6; do echo "right: 8 MB, 10 rounds, 2 threads"; done)"

  # Whoever's process ends has to stop. Everyone else goes on, and the next one gets new ones.
  d run -d --init --name t-draws --gpus all t-graphics check /mix.spv 16 100000 1 >/dev/null
  until_is 1 eval 'workers | wc -l | tr -d " "' >/dev/null
  kill -9 $(workers)
  is "its process ends" "$(d wait t-draws) $(compute 4 3 1)" "134 right: 4 MB, 3 rounds, 1 threads"
  d start t-draws >/dev/null
  until_is 1 eval 'workers | wc -l | tr -d " "' >/dev/null
  kill -9 $(helpers)
  is "the one that starts them ends" "$(compute 4 3 1)" "right: 4 MB, 3 rounds, 1 threads"
  d rm -f t-draws >/dev/null
  is "nobody is left when nobody needs it" "$(for _ in $(seq 150); do [ -z "$(helpers)" ] && break; sleep 0.1; done; helpers)" ""
  d rmi t-graphics >/dev/null
}
