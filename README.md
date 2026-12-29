# Vial

Vial will run Linux containers on a Mac, as an open source replacement for OrbStack and Docker Desktop. It's written in [Blood](https://github.com/anomalyco/blood).

**Vial isn't ready for real projects yet.** The [test plan](docs/plan.md) covers the projects we exercise and the checks that still need a physical Mac.

Use the standard `docker` command to build, pull and push images and run containers. Vial supports `docker build`, Docker Compose and commands such as `ps`, `logs`, `exec`, `cp`, `stats` and `commit`. It runs both ARM and Intel images.

Containers can reach the internet, your Mac and each other, publish ports, and use volumes and folders on your Mac. Vial tells you when you ask for something it can't do.

## Build it

You need an Apple Silicon Mac with macOS 15 or newer, Xcode's command line tools, [Blood](https://github.com/anomalyco/blood) 0.0.19, and Homebrew. For now you also need a running Docker engine, which builds the Linux kernel and FEX.

```sh
make setup        # installs the Linux linker
make all          # builds everything into build/app
```

## Use it

```sh
build/app/bin/vial start
docker --context vial run hello-world
build/app/bin/vial stop
```

`vial start` adds a Docker context called `vial` and doesn't change which one you use, so OrbStack or Docker Desktop keep working next to it. To switch, use `docker context use vial`. If you don't have `docker`, Compose or Buildx, it downloads the official ones and makes `vial` the context.

Vial keeps its images, containers and log in `~/.vial`. The VM disk, `data.img`, grows as you use it, up to 1 TiB by default. To limit a new VM to four CPUs, 4096 MiB of memory and a 32 GiB disk, use `vial start --cpus 4 --memory 4096 --disk 32`. Choose 8, 32, 128, 512 or 1024 GiB when creating the disk. Omit `--disk` on later starts to reuse it. To expand an existing disk, stop Vial and run `vial disk grow 64` for a 64 GiB disk.

`vial status` shows the VM and disk settings. If Docker can't connect, run `vial doctor` to check the VM, Docker context, Compose, Buildx and free Mac storage. It leaves your settings alone.

See [data and recovery](docs/maintenance.md) for backups, disk repair and upgrades. Use `vial resources` for project memory, CPU and storage usage. `vial diagnostics` writes a redacted support archive for you to review.

On a user-defined bridge, `docker network create --ipv6 dev` adds local IPv6 addresses alongside IPv4. You can specify one IPv4 subnet and one IPv6 `/64`. Containers can use each other's names over either protocol. Published ports and internet access still use IPv4.

Containers can use any folder that you can: `docker run -v ~/code/shop:/app …`. A writable mount can change your original files. Mac file access uses the Mac account running Vial. Changing the Linux user alone does not protect a writable Mac mount. Add `:ro` to the mount for read-only access. macOS asks once before Vial may look into some of them, such as Documents, Desktop and Downloads.

Projects made for Linux often use folders that you can't make on a Mac, such as `/etc/pihole` or `/srv/app`. Vial keeps those in its VM.

### See what runs

`vial ui` shows your projects, containers, images, volumes and Linux machines in the terminal, and keeps up with them. The arrow keys choose a container and switch between its logs, its use of CPU and memory, and a shell in it. `x` starts or stops it, `s` puts its project to sleep or wakes it, and `q` leaves. The containers don't need it, so close it whenever you like.

`vial app` opens a window with the same. Closing it ends the app, and the containers go on.

`vial menubar on` puts Vial into the menu bar, also after you log in again. The menu shows what runs, and a click on a project puts it to sleep or wakes it. `vial menubar off` takes it out. If you turn it on and see nothing, your menu bar may be full: macOS hides what doesn't fit behind `«`.

### Open containers by name

Each container has a name on your Mac, and you needn't publish a port: `web` is at `http://web.vial.local`, and the service `web` of the Compose project `shop` is at `http://web.shop.vial.local`. `vial domains` lists the names, and so does `http://vial.local`. Only your Mac knows them, so other computers can't use them.

`https://` works, too. Run `vial trust` once, so that browsers don't warn about it. macOS asks for your password, and `vial trust --undo` takes it back.

Vial finds the port that your program listens on. If there are several, or you'd like another name, use labels:

```yaml
services:
  web:
    labels:
      dev.vial.http-port: 3000
      dev.vial.domains: shop.local, admin.shop.local
```

This is for HTTP and HTTPS. For anything else, such as a database, publish the port. If OrbStack or another program already has the ports 80 and 443 of your Mac, Vial takes them as soon as they're free. To leave them alone, start Vial with `VIAL_DOMAINS=off vial start`.

### Use Linux machines

A machine is a whole Linux system that you keep, with its own packages, services and files:

```sh
vial machine create ubuntu        # or debian:13, fedora, alpine, opensuse/tumbleweed
vial machine shell ubuntu         # or a command: vial machine shell ubuntu -- uname -a
vial machine ls
vial machine delete ubuntu        # with every file in it
```

You have the same name there as on your Mac, and `sudo` doesn't ask for a password. Your home folder is there too, in the same place, unless you use `create --no-mac-files`. What listens on a port in a machine is on your Mac's `localhost`, and web servers are at `http://ubuntu.vial.local`. Machines that run when Vial stops start again with it. You can install Docker in one, and the `docker` command on your Mac doesn't see machines.

For VS Code, `rsync` and anything else that uses `ssh`, run `vial machine ssh` once. It adds a line to `~/.ssh/config`, and then `ssh ubuntu.vial.local` works. `vial machine ssh --undo` takes it back.

Don't run programs in a machine that you wouldn't trust with your containers. The administrator of a machine can do nearly everything in Vial's VM.

### Use the GPU

Containers can compute and draw with your Mac's GPU through Vulkan:

```sh
docker run --gpus all …            # or: --device /dev/dri
```

In Compose, it's `gpus: all`. Linux machines always have it. The image needs Mesa's Vulkan driver: `mesa-vulkan-drivers` in Debian 13, Ubuntu and Fedora, or `mesa-vulkan-virtio` and `vulkan-loader` in Alpine 3.24. llama.cpp with Vulkan is one program that works.

CUDA and PyTorch can't use it, and OpenGL runs on the CPU.

### Let projects sleep

A project that nobody uses can give its memory back to your Mac. Add a label to one of its containers, with how long it may be idle first:

```yaml
services:
  web:
    labels: { vial.sleep: 15m }
```

All of its containers then stop where they are, and go on when someone opens one of its ports, another project needs it, or you use `docker exec`. Jobs that run at certain times don't wake it, so leave the label out for projects that have some. `docker ps` shows its containers as running, and `vial status` says what's asleep. Use `vial sleep NAME` and `vial wake NAME` for a project or a container that isn't part of one.

### Let agents use it

Agents such as Claude Code and Codex can use Vial through `vial mcp`. Run it in a terminal once, and it prints the command that adds it to yours:

```sh
build/app/bin/vial mcp
```

In one answer, an agent then sees what runs, what failed and why. It can wait until something is ready, read only what's new in a log, start containers, and make a Linux machine to try something in.

It can look at everything, environment variables excepted, but only change what it made itself. That's whatever agents started through `vial mcp` in the same project folder, so it still holds in the next session. When someone else is connected to one of its containers, it hears who before it stops it. To let it change more, add names of containers or Compose projects to the command: `vial mcp --allow shop`, or `--allow-all`.

This prevents accidents, but it doesn't lock an agent in: one that can run commands on your Mac can still use `docker rm`.

## Work on it

The [architecture guide](docs/architecture.md) follows a Docker request through Vial and explains how the engine saves changes and recovers after a crash.

| Command | What it does |
|---|---|
| `make verify` | Builds Vial and runs the [core test suite](docs/plan.md), including stress and power-loss tests |
| `make test` | Runs the unit tests |
| `make check` | Typechecks, lints and tests RAM disk cleanup with simulated devices |
| `make kernel` | Builds the Linux kernel, which takes a few minutes the first time |
| `make fex` | Builds [FEX](https://github.com/FEX-Emu/FEX), which runs programs for Intel CPUs. It takes a few minutes the first time |
| `make graphics` | Builds virglrenderer and downloads MoltenVK, which let containers use the GPU. It takes about a minute the first time |
| `make vm-test` | Boots Linux in Vial's own virtual machine and tests its CPUs, disks and sockets |
| `make docker-test` | Installs Vial into a new home folder and uses it with the `docker` command. It downloads a few small images and BuildKit |
| `make daily-test` | Exercises [development tools and projects](docs/plan.md#development-projects-and-tools). Set `REFERENCE_CONTEXT` to a local Docker context for comparison |
| `make soak-test` | Repeats edits, builds, database writes and project sleep and wake for eight hours |
| `make project-test` | Checks live code edits, worker rebuilds and PostgreSQL recovery in a Compose project |
| `make pressure-test` | Fills a disposable guest disk and checks files after a restart |
| `make stress-test` | Uses the VM's memory, disk, shared folders and network all at once for about two minutes, and checks every byte. Its files are on a disk in memory, to spare the Mac's SSD |
| `make power-test` | Records what's written to the VM's disk while a database, other programs and Vial itself use it, and then checks what a power cut would have left, at 240 moments. It takes about three minutes, and its files are in memory, too |
| `make container-test` | Runs containers in that machine, compares them with `runc`'s, and tries to break out of them |
| `bench/run.sh` | Compares Vial's virtual machine with OrbStack's, which must be running |
| `bench/start.sh` | Compares starting, and memory while nothing happens, with OrbStack. It restarts OrbStack, so it refuses while containers run there |
| `bench/docker.sh` | Compares everyday `docker` commands with OrbStack |
| `bench/build.sh` | Compares how long `docker build` takes with OrbStack |
| `bench/network.sh` | Measures traffic between containers and your Mac, including through published ports, in Vial and OrbStack |
| `bench/files.sh` | Times file operations in shared Mac folders in Vial and OrbStack |
| `bench/intel.sh` | Times Intel programs in Vial and OrbStack. The first time, OrbStack writes about 500 MB for it |
| `make boot-test` | Boots that kernel in QEMU with Vial's first process |

## Licence

[MIT](LICENSE). The Linux kernel is a separate program under GPL-2.0, and so are the patches to it in `guest/kernel/patches`.

FEX is under the MIT licence, and so are our patches to it. It contains other libraries, whose licences are in `share/vial/fex-licences.txt` of the app.

Containers use the GPU through virglrenderer (MIT), with our patch in `graphics/patches`, and MoltenVK (Apache 2.0). Their licences are in `share/vial/graphics-licences.txt` of the app.
