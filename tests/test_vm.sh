# A developer may be running another VM from the same build. Identify ours by
# the exact disk argument and refuse to signal anything if the match is ambiguous.
test_vm_pid() {
  ps -axww -o pid=,args= | awk -v command="$PWD/build/app/libexec/viald boot " -v disk=" --disk $HOME/.vial/data.img " '
    { pid_field = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "") }
    index($0, command) == 1 && index($0, disk) { pid = pid_field; count++ }
    END { if (count != 1) exit 1; print pid }'
}
