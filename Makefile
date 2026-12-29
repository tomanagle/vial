# Vial build. `make help` lists the targets.
SHELL := /bin/bash
# Blood builds share one compiler store. A concurrent invocation supersedes the previous one.
.NOTPARALLEL:
export PATH := /opt/homebrew/bin:$(PATH)
BLOOD ?= $(HOME)/.blood/bin/blood

KERNEL_VERSION := 6.18.70
KERNEL_SHA256  := 92226180b2aebb92a50e71842f84d94d032ac5bbca38adbb9fd975ddeba4c31c
KERNEL_TAR     := build/dl/linux-$(KERNEL_VERSION).tar.xz
# Leaves a few cores free for the rest of the Mac.
KERNEL_JOBS    ?= $(shell n=$$(sysctl -n hw.ncpu); echo $$(( n > 6 ? n - 6 : 1 )))
LINUX_TARGET   := aarch64-unknown-linux-musl
# "-" signs for this Mac only. Releases will need a Developer ID.
SIGN_ID        ?= -

# Regenerate the dependency graph only when a manifest changes.
.DEFAULT_GOAL := help
build/blood.mk: tools/blood_deps.py workspace.blood $(wildcard apps/*/package.blood pkg/*/package.blood guest/*/package.blood tests/*/package.blood)
	@mkdir -p build
	@python3 $< > $@.new && mv $@.new $@
include build/blood.mk
LINUX_PROGRAMS := init engine agent runtime minder
SYSROOT       := build/sysroot/VERSIONS

.PHONY: help all programs setup check test verify project-test pressure-test boot-test vm-test container-test docker-test stress-test power-test kernel fex graphics sysroot

.PHONY: daily-test compat-test tools-test files-test network-test storage-test resource-test apps-test upstream-test soak-test

help: ## List the targets
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-10s %s\n", $$1, $$2}'

all: build/app/bin/vial ## Build Vial into build/app

# Also used on build hosts with a Linux sysroot but no Docker daemon.
programs: build/vial build/viald build/fetch build/resolve build/domains build/desktop build/menubar $(LINUX_PROGRAMS:%=build/%) build/probe ## Compile every Mac and Linux program

setup: ## Install the Linux linker
	@test -x "$(BLOOD)" || { echo "Install Blood first: https://github.com/anomalyco/blood" >&2; exit 1; }
	@command -v docker >/dev/null || { echo "Building the kernel needs a running Docker engine" >&2; exit 1; }
	@command -v ld.lld >/dev/null || brew install lld

check: ## Typecheck and lint
	$(BLOOD) check
	python3 -B tools/check_lint.py $(BLOOD)
	bash tests/memory_disk_test.sh

test: ## Run the unit tests
	$(BLOOD) test

verify: check test all boot-test vm-test container-test docker-test project-test pressure-test stress-test power-test ## Run the core checks on an Apple Silicon Mac

project-test: all ## Verify hot reload, worker builds, database recovery and optional upgrades
	tests/project.sh

pressure-test: all build/empty.ext4 ## Fill a disposable guest disk and check it after a restart
	tests/pressure.sh

boot-test: build/probe build/kernel/Image ## Boot the kernel with our init under QEMU
	tests/boot.sh

vm-test: build/viald build/initramfs.cpio build/kernel/Image build/empty.ext4 ## Boot Linux in our own VM and check it
	tests/vm.sh

container-test: build/viald build/test-machine.ext4 build/kernel/Image ## Run containers in our own VM and check them
	tests/container.sh

docker-test: all build/empty.ext4 ## Install Vial into a new home folder and use it with the docker command
	tests/docker.sh

stress-test: all ## Use memory, disk, folders and network all at once and check every byte
	tests/stress.sh

power-test: all ## See what's left on the VM's disk after a power cut, at hundreds of moments
	tests/power.sh

# Larger downloads and longer runs are opt-in. Each script owns its VM.
daily-test: compat-test tools-test files-test network-test storage-test resource-test apps-test upstream-test ## Run the development suites with REFERENCE_CONTEXT set

compat-test: all ## Compare with a local Docker engine and check sparse files
	bash tests/daily/compare.sh
	bash tests/daily/sparse.sh

tools-test: all ## Exercise Testcontainers, Dev Containers, Compose Watch and BuildKit
	bash tests/daily/tools.sh
	bash tests/daily/development.sh
	bash tests/daily/build-recovery.sh

files-test: all ## Check Git, Vite, concurrent writes and watched renames on Mac shares
	bash tests/daily/files.sh
	bash tests/daily/shared.sh
	bash tests/daily/rename.sh

network-test: all ## Check port conflicts, dual stack, DNS, WebSockets, proxies and TLS
	bash tests/daily/ports.sh
	bash tests/daily/dual.sh
	bash tests/daily/network.sh
	bash tests/daily/concurrent.sh
	bash tests/daily/reconnect.sh
	bash tests/daily/proxy.sh

storage-test: all build/empty.ext4 ## Interrupt pulls and transactions and fill a disposable Mac volume
	bash tests/daily/backup.sh
	bash tests/daily/upgrade.sh
	bash tests/daily/disk.sh
	bash tests/daily/repair.sh
	bash tests/daily/recovery.sh
	bash tests/daily/durable.sh
	bash tests/daily/metadata.sh
	bash tests/daily/logs.sh
	bash tests/daily/integrity.sh
	bash tests/daily/interrupt.sh
	bash tests/daily/host-pressure.sh

resource-test: all ## Verify VM limits, container OOM handling, cleanup and diagnostics
	bash tests/daily/resources.sh
	bash tests/daily/budgets.sh
	bash tests/daily/doctor.sh
	bash tests/daily/diagnostics.sh

apps-test: all ## Check development apps and services in local Compose fixtures
	bash tests/daily/apps.sh

upstream-test: all ## Run pinned upstream Compose projects and Laravel Sail
	bash tests/daily/upstream.sh

soak-test: all ## Exercise a project for eight hours and save resource samples
	bash tests/daily/soak.sh

build/viald: apps/viald/viald.entitlements
	$(BLOOD) build viald.main -o $@
	codesign --force --sign "$(SIGN_ID)" --entitlements apps/viald/viald.entitlements $@

build/fetch build/resolve build/domains build/vial build/desktop build/menubar: build/%:
	$(BLOOD) build $*.main -o $@

# Vial as it's installed: programs people type in `bin`, and what those need in the other folders.
APP := build/app
DISK_TEMPLATES := $(addprefix $(APP)/share/vial/data.ext4.,8 32 128 512)
APP_PARTS := $(patsubst apps/vial/maintenance/%,$(APP)/libexec/maintenance/%,$(wildcard apps/vial/maintenance/*.py)) $(DISK_TEMPLATES) $(APP)/libexec/viald $(APP)/libexec/fetch $(APP)/libexec/resolve $(APP)/libexec/domains $(APP)/share/vial/kernel $(APP)/share/vial/root.erofs $(APP)/share/vial/data.ext4 $(APP)/share/vial/fex-licences.txt \
  $(APP)/libexec/graphics/virgl_render_server $(APP)/libexec/graphics/libMoltenVK.dylib $(APP)/libexec/graphics/abilities $(APP)/share/vial/graphics-licences.txt \
  $(APP)/libexec/VialMenu.app $(APP)/Vial.app

$(APP)/bin/vial: build/vial $(APP_PARTS)
$(filter $(APP)/libexec/maintenance/%,$(APP_PARTS)): $(APP)/libexec/maintenance/%: apps/vial/maintenance/%
$(APP)/libexec/viald: build/viald
$(APP)/libexec/fetch: build/fetch
$(APP)/libexec/resolve: build/resolve
$(APP)/libexec/domains: build/domains
$(APP)/share/vial/kernel: build/kernel/Image
$(APP)/share/vial/root.erofs: build/root.erofs
$(APP)/share/vial/data.ext4: build/data.ext4
$(DISK_TEMPLATES): $(APP)/share/vial/data.ext4.%: build/data.ext4.%
$(APP)/share/vial/fex-licences.txt: build/fex/fex-licences.txt
$(addprefix $(APP)/libexec/graphics/,virgl_render_server libMoltenVK.dylib abilities): $(APP)/libexec/graphics/%: build/graphics/%
$(APP)/share/vial/graphics-licences.txt: build/graphics/graphics-licences.txt
$(APP)/bin/vial $(filter-out %.app,$(APP_PARTS)):
	@mkdir -p $(@D)
	@rm -f $@
	cp -c $< $@

# The window, and the item in the menu bar. Each is a folder that macOS shows as one program. A new file takes the place of
# the old one, because macOS ends programs whose file changes.
$(APP)/Vial.app: build/desktop apps/desktop/Info.plist
$(APP)/libexec/VialMenu.app: build/menubar apps/menubar/Info.plist
$(APP)/Vial.app $(APP)/libexec/VialMenu.app: build/Vial.icns
	@mkdir -p $@/Contents/MacOS $@/Contents/Resources
	cp $(filter %.plist,$^) $@/Contents/Info.plist
	cp build/Vial.icns $@/Contents/Resources/Vial.icns
	cp -c $(filter build/desktop build/menubar,$^) $@/new && mv -f $@/new $@/Contents/MacOS/$(basename $(@F))
	codesign --force --sign "$(SIGN_ID)" $@
	@touch $@

# The same picture in each size that macOS uses.
build/Vial.icns: apps/desktop/icon.svg
	@mkdir -p build/Vial.iconset
	for n in 16 32 128 256 512; do \
	  sips -s format png -Z $$n $< --out build/Vial.iconset/icon_$${n}x$${n}.png >/dev/null && \
	  sips -s format png -Z $$((n * 2)) $< --out build/Vial.iconset/icon_$${n}x$${n}@2x.png >/dev/null || exit 1; \
	done
	iconutil --convert icns --output $@ build/Vial.iconset

$(LINUX_PROGRAMS:%=build/%) build/probe: build/%: $(SYSROOT)
	BLOOD_MUSL_SYSROOT="$(CURDIR)/build/sysroot" $(BLOOD) build $*.main --target $(LINUX_TARGET) -o $@

# The kernel unpacks this as its first root filesystem.
build/initramfs.cpio: build/probe
	@mkdir -p build/initramfs/proc build/initramfs/sys build/initramfs/dev build/initramfs/data
	cp build/probe build/initramfs/init
	cd build/initramfs && printf '%s\n' data dev init proc sys | cpio --quiet -o -H newc -R 0:0 > ../$(@F)

# The VM's own files, which nothing can change while it runs.
build/root.erofs: $(LINUX_PROGRAMS:%=build/%) build/fex/fex guest/image/Dockerfile
	docker build --quiet --platform linux/arm64 --tag vial-image guest/image
	docker run --rm -v "$(CURDIR)/build:/build" vial-image sh -c \
	  'cd /build && install -m 755 $(LINUX_PROGRAMS) fex/fex /root-disk/bin/ && rm -f root.erofs && \
	   mkfs.erofs --quiet -T 0 --all-root root.erofs /root-disk'

# What a new VM starts with for images and containers. It looks like 1 TB to Linux and takes a few MB
# on the Mac, because macOS only stores what was written.
build/data.ext4: GIB := 1024
build/data.ext4.%: GIB = $(patsubst data.ext4.%,%,$(@F))
build/data.ext4 build/data.ext4.8 build/data.ext4.32 build/data.ext4.128 build/data.ext4.512: guest/image/Dockerfile
	docker build --quiet --platform linux/arm64 --tag vial-image guest/image
	docker run --rm -v "$(CURDIR)/build:/build" vial-image sh -c \
	  'cd /build && rm -f $(@F) && truncate -s $(GIB)G $(@F) && \
	   mke2fs -q -t ext4 -m 0 -E assume_storage_prezeroed=1,lazy_journal_init=1,root_owner=0:0 $(@F)'

# An empty disk for tests. It's 1 GB to the guest and about 1 MB on the Mac.
build/empty.ext4: tests/disk/Dockerfile
	docker build --quiet --platform linux/arm64 --tag vial-test-disk tests/disk
	docker run --rm -v "$(CURDIR)/build:/build" vial-test-disk sh -c \
	  'rm -f /build/empty.ext4 && truncate -s 1G /build/empty.ext4 && mke2fs -q -t ext4 /build/empty.ext4'

# The disk of a machine that checks our container runtime.
build/test-machine.ext4: build/runtime $(wildcard tests/container/*)
	docker build --quiet --platform linux/arm64 --tag vial-test-machine tests/container
	docker run --rm -v "$(CURDIR)/build:/build" -v "$(CURDIR)/tests/container:/in:ro" vial-test-machine sh -c \
	  'mkdir /machine/tests && cp /build/runtime /in/checks.sh /in/docker.jq /machine/tests/ && \
	   rm -f /$@ && truncate -s 256M /$@ && mke2fs -q -t ext4 -d /machine /$@'

sysroot: $(SYSROOT) ## Assemble the C library that Linux programs link against
$(SYSROOT): guest/sysroot/Dockerfile
	docker build --quiet --platform linux/arm64 --output type=local,dest=build/sysroot guest/sysroot
	@touch $@

build/fex/fex-licences.txt: build/fex/fex ;
fex: build/fex/fex ## Build FEX, which runs programs for Intel CPUs
build/fex/fex: guest/fex/Dockerfile guest/fex/ranges_test.cpp guest/fex/patches $(wildcard guest/fex/patches/*)
	docker build --quiet --platform linux/arm64 --output type=local,dest=build/fex guest/fex
	@touch $@ $(@D)/fex-licences.txt

GRAPHICS := $(addprefix build/graphics/,libMoltenVK.dylib abilities graphics-licences.txt)
$(GRAPHICS): build/graphics/virgl_render_server ;
graphics: build/graphics/virgl_render_server ## Build what lets containers use the graphics chip
build/graphics/virgl_render_server: graphics/build.sh graphics/check.c graphics/abilities.c graphics/requirements.txt $(wildcard graphics/patches/*)
	graphics/build.sh
	codesign --force --sign "$(SIGN_ID)" build/graphics/libMoltenVK.dylib
	codesign --force --sign "$(SIGN_ID)" $@
	@touch $@ $(GRAPHICS)

kernel: build/kernel/Image ## Build the Linux kernel
build/kernel/Image: guest/kernel/vial.config guest/kernel/patches $(wildcard guest/kernel/patches/*) guest/kernel/build-in-container.sh guest/kernel/Dockerfile $(KERNEL_TAR)
	@mkdir -p build/kernel
	docker build --quiet --platform linux/arm64 --tag vial-kernel-build guest/kernel
	docker run --rm --platform linux/arm64 \
	  -v "$(CURDIR)/guest/kernel:/in:ro" -v "$(CURDIR)/build/dl:/dl:ro" \
	  -v vial-kernel-src:/src -v "$(CURDIR)/build/kernel:/out" --tmpfs /obj:exec,size=4g \
	  vial-kernel-build /in/build-in-container.sh $(KERNEL_VERSION) $(KERNEL_JOBS)

$(KERNEL_TAR):
	@mkdir -p $(@D)
	curl -fL --output $@.part https://cdn.kernel.org/pub/linux/kernel/v6.x/$(@F)
	echo "$(KERNEL_SHA256)  $@.part" | shasum -a 256 -c -
	mv $@.part $@
