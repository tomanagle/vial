# Data and recovery

Maintenance commands use the Python 3 supplied with the Xcode command line tools. They follow `VIAL_HOME`. Keep backups on trusted storage, separate from the VM. They can contain secrets. Checksums detect accidental damage and do not authenticate a backup.

## Back up a whole VM

Stop Vial and choose a new directory. The backup includes the guest disk, including images, containers, machines and disk volumes. Save Mac bind mounts and host configuration separately.

```sh
vial stop
vial backup ~/Backups/shop
vial restore ~/Backups/shop --verify
```

On a fresh installation, run `vial restore ~/Backups/shop` and then `vial start`. To replace an existing stopped disk, add `--replace`. Vial verifies the new disk before switching and retains the old disk alongside it. Keep spare space for both. Preserve sparse files when copying backups.

## Copy a local volume

Leave Vial running, stop all writers and keep them stopped during backup. The helper uses Alpine 3.22 in a temporary container. This copies ordinary files, links, ownership and modes. Use the whole disk for extended attributes, ACLs and multi-volume consistency.

```sh
vial backup ~/Backups/records --volume shop_records
vial restore ~/Backups/records --volume restored_records
```

Restore requires a new volume name. Point the project at the restored volume and check its contents before retiring the original.

## Upgrade a disk

The first launch with an unversioned disk creates a private APFS clone named `pre-upgrade-*.img`. Format 1 keeps the existing ext4 layout and uses the engine's durable records. Vial records the format after the new engine answers. A failed launch rolls back to the snapshot and preserves the failed attempt. If interrupted, the next launch resolves the pending upgrade before trying again. An unknown version stops startup.

These clones share storage on the same Mac. Keep an independent backup and remove old clones only after verifying your projects.

## Manage disk space

Use `vial disk` to see host allocation, guest free space and the bytes written to each Compose project's container layers and local volumes. Unlabelled objects appear under `(unassigned)`. Image layers and caches can be shared across projects. The report warns below 5 GiB free on the Mac. Guest warnings start below 10% free or 1 GiB, whichever is smaller.

For offline changes install `brew install e2fsprogs`. Make a backup, run `vial stop`, then use `vial disk grow 64` to grow to 64 GiB or `vial disk reclaim` to copy only allocated ext4 blocks. Growth accepts whole GiB up to 1024. Neither command deletes Docker objects. Vial validates a temporary copy before switching. Leave enough Mac space for that copy. APFS snapshots can retain blocks after compaction.

## Inspect and recover a stopped VM

Install `e2fsprogs` and stop Vial. Run `vial repair` for a read-only ext4 check and a scan of image, container, network and volume records. It reports missing layers, duplicate tag owners and possible orphans. An orphan is a lead for investigation. Vial never deletes it during inspection.

- `vial repair --fix-filesystem` runs the conservative filesystem repair mode on a clone and validates it before switching. The prior disk is retained.
- `vial repair --recover DIR` replaces the whole disk from a verified backup and retains the damaged disk. Changes after the backup will be absent from the recovered VM.

Preserve the original and the journal if repair fails. Filesystem repair cannot reconstruct invalid application records.

## Resource defaults

`vial resources` groups running and stopped containers by Compose project and reports current memory, cumulative CPU seconds and disk usage. Disk attribution uses Compose labels. Containers outside Compose appear by name for CPU and memory, and their unlabelled storage is grouped separately.

Stop Vial before changing the settings. Omitted settings retain their current values.

```sh
vial stop
vial resources set --log-mib 10 --log-files 3 --cache-mb 4096 --reclaim-seconds 30
vial start
```

Log defaults apply to newly created containers. Explicit Docker options take precedence. A log size of zero leaves rotation disabled by default. The cache budget is a BuildKit garbage collection target in decimal MB. Active builds can exceed it. Zero restores BuildKit defaults. The guest agent checks file-cache memory at the chosen interval (5–3600 seconds, default 30) and checks more often under Mac memory pressure. These settings live in `resources.json` in the Vial home, outside the guest disk.

## Collect diagnostics

Run `vial diagnostics` or `vial diagnostics report.zip`. Vial creates a private ZIP with a single `report.json`. It does not upload anything. Review the report before sharing it.

The report includes host and guest storage, VM health, counts of recognized error categories in the last MiB of the VM log, and up to 32 recent failed HTTP responses by method, API category and status. It omits raw errors, object names, paths, headers, request bodies, environment values and container output. The request history is in memory and resets on engine restart. Errors inside an already open stream may have no HTTP failure status. If the engine is down, the report marks collection incomplete and retains the available host measurements.
