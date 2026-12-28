# Turns what `runc spec` writes into what Docker would ask for by default. The input is that file,
# and $list is Docker's own list of system calls, which this narrows to arm64 and these rights.
["CAP_CHOWN", "CAP_DAC_OVERRIDE", "CAP_FSETID", "CAP_FOWNER", "CAP_MKNOD", "CAP_NET_RAW", "CAP_SETGID",
 "CAP_SETUID", "CAP_SETFCAP", "CAP_SETPCAP", "CAP_NET_BIND_SERVICE", "CAP_SYS_CHROOT", "CAP_KILL",
 "CAP_AUDIT_WRITE"] as $rights
| def applies: (.arches // ["arm64"] | index("arm64")) and (.caps // $rights | any(. as $c | $rights | index($c)));
  def listed: (.arches // [] | index("arm64")) or (.caps // [] | any(. as $c | $rights | index($c)));
  .process.terminal = false
| .process.noNewPrivileges = false
| .process.env += ["HOME=/root"]
| .process.capabilities = {bounding: $rights, effective: $rights, permitted: $rights}
| .process.rlimits = []
| .root = {path: "/image", readonly: false}
| .linux.sysctl = {"net.ipv4.ip_unprivileged_port_start": "0", "net.ipv4.ping_group_range": "0 2147483647"}
| .linux.seccomp = {
    defaultAction: $list[0].defaultAction,
    defaultErrnoRet: $list[0].defaultErrnoRet,
    architectures: ["SCMP_ARCH_AARCH64"],
    syscalls: [$list[0].syscalls[] | select((.includes // {} | applies) and (.excludes // {} | listed | not))
      | {names, action, errnoRet, args} | with_entries(select(.value != null))]
  }
