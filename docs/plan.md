# When is Vial ready for daily use?

The first goal is to run a local development project on an Apple Silicon Mac. You should be able to edit code, rebuild a service, restart your Mac and update Vial without losing work. Keep the warning in the [README](../README.md) until we can repeat the checks below on a release candidate.

## 1. Build from a clean checkout

- [ ] Fix [sparse archive handling](https://github.com/tomanagle/vial/issues/1). Test that supported archives preserve file contents and sizes, and unsupported ones give a clear error.
- [ ] Run `make check` and `make test` on every change. Require all selected tests to pass with none refused.
- [ ] Follow the README on a Mac without an existing Vial build. Run `make setup`, `make all`, `make boot-test` and `make vm-test`. Record the macOS and tool versions with the results.

## 2. Run a real Compose project

- [ ] Run `make container-test` and `make docker-test` with Compose and Buildx installed. Check the output for skipped suites. [The Docker test script](../tests/docker.sh) skips some checks when it can't find the plugins.
- [ ] Add a repeatable Compose test with a web app, a worker and PostgreSQL. Mount the source from the Mac and keep the database in a named volume.
- [ ] Edit a file on the Mac and verify the running app reloads. Rebuild the worker, check service discovery and published ports, then run `docker compose down` and `up` without deleting volumes. Verify the rows written before shutdown.

## 3. Recover from interruptions

- [ ] Run `make stress-test` and `make power-test`. Investigate any data mismatch, hang or unexpected process exit.
- [ ] Repeat the project test across Mac sleep, a reboot and a Vial update. Check that committed rows and source files survive and that ports work again.
- [ ] Document how to back up a project and restore it to a fresh Vial installation. Have someone else follow the instructions and verify the restored data.

## 4. Try the release on another Mac

- [ ] Test on macOS 15 and the newest supported release. Confirm that starting and stopping Vial leaves an existing Docker context usable.
- [ ] Document what containers and Linux machines can access on the Mac. Verify read-only mounts and `--no-mac-files` with disposable test files.
- [ ] Publish the tested versions, known limitations and recovery steps. Keep the warning while any repeatable data loss, unintended file access or failure of the project test remains open.
