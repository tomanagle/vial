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
