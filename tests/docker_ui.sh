# Checks of `vial ui` for docker.sh, which has the functions they use.

# Types into `vial ui`, or waits for what it shows. See typist.py.
type_in() { python3 -I tests/typist.py 130x30 "$@" -- "$vial" ui 2>&1 && echo fine; }

# Other checks run at the same time, so the project has a name that comes first in the list. Its containers follow it: db, old and web.
interface() {
  local got down='\x1b[B' right='\x1b[C' shop="--label com.docker.compose.project=0shop --label com.docker.compose.service"
  d volume create ui-data >/dev/null
  d run -d --name 0shop-web-1 $shop=web $image sh -c 'echo first words; while :; do sleep 1; echo; done' >/dev/null
  d run -d --name 0shop-db-1 $shop=db -v ui-data:/data $image sh -c 'trap exit TERM; while :; do sleep 0.1; done' >/dev/null
  d run --name 0shop-old-1 $shop=old $image sh -c 'echo old words; exit 7' >/dev/null
  got=$(curl -s --unix-socket "$HOME/.vial/run/docker.sock" http://vial/vial/overview)
  has "what vial ui asks for" "$got" '"Name":"0shop-web-1","Service":"web","Image":"'$image'"'
  has "volumes in it" "$got" '"Volumes":["ui-data"]'
  has "an exit code in it" "$got" '"State":"exited","Health":"","ExitCode":7'

  is "logs in vial ui" "$(type_in =0shop $down$down$down "=first words" q)" fine
  is "the log of a container that ended" "$(type_in =0shop $down$down "=old words" q)" fine
  # BusyBox's shell asks where the cursor is, and forgets up to 10 characters that come together with the answer. It can have the spaces.
  is "a shell in vial ui" "$(type_in =0shop $down$down$down "=first words" $right =Image $right "=Press Enter" '\r' '=/ #' \
    '          \recho up$((40+2))down; exit 3\r' =up42down '=exit code 3' q)" fine
  is "volumes and images in vial ui" "$(type_in =0shop 3 =ui-data 2 "=$image" q)" fine
  is "stop in vial ui" "$(type_in =0shop $down '=stop 0shop-db-1' x '=has stopped' q; d inspect 0shop-db-1 --format '{{.State.Status}}')" "fine
exited"
  is "start in vial ui" "$(type_in =0shop $down '=start 0shop-db-1' x '=runs.' q; d inspect 0shop-db-1 --format '{{.State.Status}}')" "fine
running"
  is "sleep in vial ui" "$(type_in =0shop s '=is asleep' q; rest_of 0shop)" "fine
asleep"
  is "wake in vial ui" "$(type_in =0shop s '=is awake' q; rest_of 0shop)" "fine
running"
  is "vial ui without a terminal" "$("$vial" ui </dev/null 2>&1)" "vial: vial ui needs a terminal"
  # Turning it on would show it on this Mac's screen, so that isn't tested here.
  is "the item in the menu bar" "$("$vial" menubar; "$vial" menubar sideways 2>&1)" "The item in the menu bar is off. Turn it on with: vial menubar on
vial: say on or off, such as: vial menubar on"
  d rm -f 0shop-web-1 0shop-db-1 0shop-old-1 >/dev/null
  d volume rm ui-data >/dev/null
}
