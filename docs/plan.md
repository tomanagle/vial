# Checking Vial for daily development

The first target is a developer running a local Compose project on an Apple Silicon Mac. The project should pick up source edits, preserve data across restarts and keep its services separate from other projects.

## What runs automatically

[GitHub Actions](../.github/workflows/check.yml) runs on pushes and pull requests. The Linux job checks script and patch syntax, validates the Compose project and builds the guest C library and headers. The Mac job checks and lints the Blood workspace, runs the unit tests and compiles the Mac and Linux programs.

The hosted checks do not boot Vial. Run `make verify` on an Apple Silicon Mac with the [build prerequisites](../README.md#build-it). It builds the app and runs all the checks below, including the unit tests. It downloads images, creates temporary VMs and RAM disks, and puts the Mac under load. Run one copy at a time. The Docker suite needs working Compose and Buildx plugins and reports a failure if either is unavailable.

## What to verify

| Command | What must happen |
|---|---|
| `make check test` | Typechecking and linting succeed. All selected tests pass. The OCI reader preserves data and holes when explicitly enabled. Image loading and unpacking reject unsupported sparse archives. |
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

## Access to Mac files

- A container can use Mac paths supplied as bind mounts. A writable mount lets the container change the originals. Use `:ro` for files it only needs to read. The [Compose fixture](../tests/project/compose.yaml) runs its web process as a non-root user with a read-only filesystem, no effective capabilities and no new privileges. The test checks the process settings and attempts writes to both mounts and the root filesystem.
- Linux machines mount the Mac home folder by default. `vial machine create --no-mac-files alpine private` omits that mount. The [machine test](../tests/docker_machines.sh) checks the same disposable file with and without it. A machine administrator still has broad access within the shared VM.
- Anyone who controls the Docker socket can request new mounts. Use trusted workloads and keep the socket out of containers that do not need it.

## Checks that need a physical Mac

Before removing the readiness warning, repeat the project on the oldest and newest supported macOS versions. With the project running, sleep and wake the Mac, then reboot it and start Vial again. Check the database rows, file watching, service names and published ports after each interruption. Verify the previously selected Docker context still works. A guest restart or simulated power cut does not exercise macOS sleep or a host reboot.
