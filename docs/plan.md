# Checking Vial for daily development

The first target is a developer running a local Compose project on an Apple Silicon Mac. The project should pick up source edits, preserve data across restarts and keep its services separate from other projects.

## What runs automatically

[GitHub Actions](../.github/workflows/check.yml) runs on pushes and pull requests. The Linux job checks script and patch syntax, validates the Compose project and builds the guest C library and headers. The Mac job checks and lints the Blood workspace, runs the unit tests and compiles the Mac and Linux programs.

The hosted checks do not boot Vial. Run `make verify` on an Apple Silicon Mac with the [build prerequisites](../README.md#build-it). It builds the app and runs the core checks in the first table, including the unit tests. It downloads images, creates temporary VMs and RAM disks, and puts the Mac under load. Run one copy at a time. The Docker suite needs working Compose and Buildx plugins and reports a failure if either is unavailable.

## Core checks

| Command | What must happen |
|---|---|
| `make check test` | Typechecking succeeds with no workspace lint advisories. Simulated test disks verify that cleanup checks the device and volume UUID before detaching. All selected tests pass. GNU PAX 1.0 sparse files keep their holes when unpacked. Unsupported sparse formats are rejected. |
| `make boot-test vm-test` | Linux boots under QEMU and Vial. CPUs, disk persistence, sockets and shutdown work. |
| `make container-test` | The runtime matches the reference behavior for supported settings, including mounts, capabilities and system call filters. |
| `make docker-test` | The Docker CLI, Compose and Buildx work against a new Vial home. Tests cover shared folders, image transfers, networking, Linux machines and VM recovery. |
| `make project-test` | A Node web app reloads after a Mac editor replaces a source file. Rebuilding a worker leaves the web and PostgreSQL containers in place. Committed rows survive Compose teardown, a Vial restart and an abrupt VM stop. |
| `make pressure-test` | A disposable 1 GiB guest disk fills up. After space is freed, a new write succeeds. Files from before and after the failure survive a restart. |
| `make stress-test` | Concurrent work under memory, disk and network pressure finishes without data mismatches. |
| `make power-test` | The replay checks filesystem and database consistency at 240 simulated power cuts. Selected disk images boot again. |

### Test an upgrade

Keep the previous build in a separate folder with its programs and guest image together. Run the following from the checkout being tested.

```sh
PREVIOUS_VIAL=/path/to/previous/app/bin/vial make project-test
```

The [project test](../tests/project.sh) starts the previous build with a temporary home, writes a row and stops it. The current build reopens that disk and verifies the row before continuing. Without `PREVIOUS_VIAL`, the entire test uses the current build.

## Development projects and tools

Use `REFERENCE_CONTEXT=orbstack make daily-test` to run the following suites in order. Substitute another local Docker context with a Unix socket and support for `docker image save --platform` if needed. The comparison runs temporary containers on that engine and may download Alpine. Each script uses a separate Vial home and disk under `build`. The crash tests select the test VM by its disk path. The Mac disk test fills a private RAM disk.

Install `e2fsprogs` with Homebrew for the offline disk checks. Install Docker with Compose and Buildx, Node.js 22.12 or later with npm, Python 3 and OpenSSL. Allow several gigabytes for images and builds. The larger projects request 8 GiB of VM memory. Registry limits, package downloads and upstream changes can affect a run. To preload images into the temporary VM, set `LAB_IMAGES` to the absolute path of a trusted `docker image save` archive. Builds and explicit pulls can still need the network.

| Command | What the test checks |
|---|---|
| `make compat-test` | Compare users, groups, mounts, capabilities, cgroups and network isolation with Docker. Import its image export. Round-trip GNU PAX sparse files through image layers and `docker cp`. |
| `make tools-test` | Run Testcontainers in Node, Python, Java and Go, the Python Docker SDK and the Dev Containers CLI. Check Compose Watch, SSH and cache mounts, a private registry with a temporary credential helper, and a cached image offline. Run concurrent builds with secret mounts and interrupt a build during a locked cache write, first by cancellation and then by terminating the guest builder. |
| `make files-test` | Verify guest advisory locks, atomic replacements in both directions, Unicode paths, host permissions and offline npm installs sharing a cache. Switch Git branches under Vite, replace source files, check symlinks, filename case and executable bits, compare concurrent writes, read 200,000 files and verify 10,000 watched renames. |
| `make network-test` | Rebuild and restart ten independent Compose projects, then tear down half and check the others. Check localhost conflicts, dual-stack service discovery, static addresses across restarts, overlapping service names in two projects, DNS after replacement, 300 ordered WebSocket messages, reconnection and HTTPS through a CONNECT proxy with a private CA. |
| `make storage-test` | Restore whole disks and volumes, simulate a failed upgrade, grow and compact a disk, and verify read-only inspection and explicit repair. Recover a repaired image after incomplete discovery. Check tag, volume and network changes after a sudden stop. Verify failed changes on a full guest disk leave inspection and events unchanged. Exercise disabled logging, rotation and live readers. Crash during a PostgreSQL migration and verify PostgreSQL, MySQL and Redis records. Recreate empty volumes. Interrupt an image pull, retry and check the contents. Fill the Mac backing volume, free space and verify writes across restarts. |
| `make resource-test` | Check VM resource settings, a container memory limit, survival of a second container, build cache cleanup, disk reuse resource defaults and redacted diagnostics with the engine up and down. |
| `make apps-test` | Edit a Next.js page backed by PostgreSQL and Redis, run a Django task with Celery, load WordPress with MySQL and probe Elasticsearch, MinIO and n8n. |
| `make upstream-test` | Fetch pinned upstream revisions. Check Prometheus and Grafana, Django, WordPress and Supabase before and after Compose restarts. Build the Laravel Sail PHP 8.4 runtime, create a Laravel app, migrate it and run its tests. |

To repeat just one project after `make all`, run `bash tests/daily/upstream.sh supabase` or `bash tests/daily/apps.sh next`. The tool and project tests execute third-party code. Testcontainers and Dev Containers control the temporary Docker engine. Review the fixtures before using them with sensitive data.

### Overnight run

Run `make soak-test` separately. Its default duration is eight hours with a 20-second pause between cycles. For a short exercise use `SOAK_SECONDS=1200 SOAK_PAUSE=5 make soak-test`. Each cycle edits the web service, writes a database row, builds and runs a worker, sleeps and wakes the project and checks the response and container count. The final checks count committed rows and compare the containers, networks and volumes before setup and after teardown.

The script prints a CSV path under `build` with elapsed seconds, cycle, VM resident memory, CPU usage, allocated disk space, open file counts for the VM process and guest engine, and container, network and volume counts. After five warmup cycles, it compares the first ten samples with the last two ten-sample windows. It flags successive increases exceeding 512 MiB of memory, 30 CPU percentage points, 1 GiB of allocated disk, 32 host descriptors or 16 guest engine descriptors relative to the baseline. Any sustained increase across those windows in container, network or volume counts also fails the run. Inspect a failure for growing caches and logs as well as leaked resources.

## Access to Mac files

- A container can use Mac paths supplied as bind mounts. A writable mount lets the container change the originals. Use `:ro` for files it only needs to read. The [Compose fixture](../tests/project/compose.yaml) runs its web process as a non-root user with a read-only filesystem, no effective capabilities and no new privileges. The test checks the process settings and attempts writes to both mounts and the root filesystem.
- Linux machines mount the Mac home folder by default. `vial machine create --no-mac-files alpine private` omits that mount. The [machine test](../tests/docker_machines.sh) checks the same disposable file with and without it. A machine administrator still has broad access within the shared VM.
- Anyone who controls the Docker socket can request new mounts. Use trusted workloads and keep the socket out of containers that do not need it.

## Checks that need a physical Mac

Before removing the readiness warning, repeat the project on the oldest and newest supported macOS versions. With the project running, sleep and wake the Mac, then reboot it and start Vial again. Check the database rows, file watching, service names and published ports after each interruption. Verify the previously selected Docker context still works. A guest restart or simulated power cut does not exercise macOS sleep or a host reboot.

For a Wi-Fi or VPN handover, run `ROAM_MODE=manual bash tests/daily/reconnect.sh` after building Vial. Switch the Mac's connection when prompted. Set `ROAM_HOST` to an optional hostname that should resolve and accept trusted TLS on port 443 after the change. The default test disconnects and reconnects a container only. Check real Mac sleep, battery use, idle CPU and memory pressure separately from VM and container limits.
