# How Vial fits together

Follow a Docker request from the Mac into the Linux guest. The host owns the VM and the user interface. The guest owns the Docker objects and their on-disk records.

| Area | Where to make a change |
|---|---|
| Commands, desktop and menu bar | [CLI](../apps/vial), [desktop](../apps/desktop) and [menu bar](../apps/menubar). Put shared requests and presentation state in [client](../pkg/client). |
| Virtual machine | [viald](../apps/viald) runs the VM. [vmm](../pkg/vmm) assembles devices from [virtio](../pkg/virtio) and [sharefs](../pkg/sharefs). [ports](../pkg/ports) defines shared connection details. |
| Linux guest | [init](../guest/init) brings up the guest. [engine](../guest/engine) serves Docker requests. [runtime](../guest/runtime) runs containers. [linux](../pkg/linux) wraps Linux system calls. |
| Shared formats | Use [http1](../pkg/http1) for HTTP framing, [oci](../pkg/oci) for image and runtime formats, and [buildkit](../pkg/buildkit) for the builder protocol. |

## A change to a container

[The event loop](../guest/engine/serve.blood) owns the live lists of clients, containers and jobs. Entries can be reused. Check the run number before acting on a timer. Keep HTTP parsing and responses in [routes](../guest/engine/routes.blood). Pass the affected records to the code that decides what changes.

1. Decode the request. Merge a partial update with the existing settings before calling [effective_terms](../guest/engine/terms.blood). Creation, updates and restoration share this validation.
2. Apply defaults and resolve namespace partners by ID. Use the typed settings for execution. `Terms.record` preserves unrelated JSON fields for compatibility. `whole_terms` fills in the Docker inspection response. Reject a known unsupported behavior before saving it.
3. Prepare the change, persist it and then publish the new state and success event. [Lifecycle operations](../guest/engine/lifecycle.blood) distinguish changes a user requests from checkpoints of a process that has already started or exited. A failed checkpoint is logged.
4. Test what Docker reports, what the process sees, which events arrive and what survives a restart. A live resource update can reach the kernel before saving its metadata fails. Vial restores the previous kernel limits before reporting failure. If that fails, Docker info and Vial status flag the container until it restarts with its saved limits.

## Disk and recovery

[Record replacement](../guest/engine/persistence.blood) writes a sibling file, flushes and closes it, renames it into place and flushes the parent directory. Removing a record also flushes its directory. Moving a directory to the trash flushes both parents. If the final flush fails, the caller sees an error and the new name may already be visible on disk. Recheck the state after a restart before retrying. Application data in a volume still follows the application's own write and flush policy.

Creation uses `/data/containers/new-<id>` until the container record is ready. Startup can identify interrupted creations by that name. An unreadable record under a published ID is preserved.

[The catalog](../guest/engine/catalog.blood) plans tag ownership before changing the live image list. For a transfer involving multiple images, [the journal](../guest/engine/journal.blood) stores the replacement records and writes a decision to `/data/images/.names`. Startup replays the decision before loading images. It verifies the digest of each staged or already installed record. A failure after the decision can complete on restart even if the client saw an error. A journal that cannot be replayed stops startup.

[Inventory](../guest/engine/inventory.blood) records failed scans and reads. It plans all deletions before applying any. Incomplete discovery pauses automatic collection and blocks prune requests. Check `vial doctor`, `docker info` and the engine log for the affected paths. Stop Vial and preserve a copy of the data disk before repair. Restore from a known good copy and verify the warnings are gone before pruning. Keep journal and staged files together.

## Container logs

[Log settings](../guest/engine/log_config.blood) accept the default `json-file` driver and `none`. With `none`, attached output still works, no new log is written and `docker logs` reports that logging is disabled. Old log files are not retroactively erased.

By default there is no size limit. For example, `--log-opt max-size=10m --log-opt max-file=3` keeps the current file and up to two older files. The file count must be between 1 and 64. Rotation happens between complete records, so one record may exceed a small limit. Compression is unsupported. [Readers](../guest/engine/log.blood) hold open the segments of their initial snapshot. A follower that falls more than 8 MiB behind can be disconnected.

## Working on the code

- `make programs` uses [the workspace graph](../tools/blood_deps.py) to select affected binaries. Use `make -n -W apps/menubar/menubar.blood programs` to inspect one change without editing a source file.
- `make check test` checks the workspace, runs the simulated test-disk ownership checks and runs unit tests. Dependency advisories remain visible. New workspace advisories fail the check.
- Exercise storage failures with the [record](../guest/engine/persistence_tests.blood), [journal](../guest/engine/journal_tests.blood) and [inventory](../guest/engine/inventory_tests.blood) tests. They use an in-memory filesystem. Use `make storage-test` for Docker requests on disposable disks.
- Follow the [test plan](plan.md) for runtime, Docker compatibility, Compose and longer reliability checks.
