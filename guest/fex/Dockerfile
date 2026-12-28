# FEX runs programs for Intel CPUs. It's one program without libraries, so it works in every container.
# `make fex` exports the last stage to build/fex.
FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS build
RUN apt-get update -q && apt-get install -yq --no-install-recommends \
      binutils ca-certificates clang cmake git libc6-dev libstdc++-14-dev lld llvm ninja-build pkg-config python3 python3-setuptools

# The commit is FEX-2612.1. It also says which commits of its parts to get, and git checks all of them.
# Those that aren't here are for tests, games and other systems.
RUN git init -q /src && cd /src && \
    git fetch -q --depth 1 https://github.com/FEX-Emu/FEX.git 89de358992ff7d14a789010f320d067866d9697d && \
    git -c advice.detachedHead=false checkout -q FETCH_HEAD && \
    git submodule update -q --init --depth 1 --jobs 6 \
      External/Vulkan-Headers External/drm-headers External/fmt External/jemalloc_glibc External/range-v3 External/rpmalloc \
      External/tracy External/unordered_dense External/vixl External/xxhash External/zydis Source/Common/cpp-optparse
# In the order of their names. Each says what it's for, and some build on earlier ones.
COPY patches /patches
RUN cd /src && git apply --index /patches/*.patch
COPY ranges_test.cpp /
RUN clang++ -std=c++20 -O2 -Wall -I/src/FEXCore/include -I/src/FEXCore/Source -I/src/External/fmt/include -o /ranges_test /ranges_test.cpp && \
    /ranges_test

# Every Mac that Vial supports has at least an M1. What newer ones can do, FEX finds out when it starts.
#
# FEX always sits at the same address, the first one that Intel programs can't use. Anywhere else, it would have to
# correct 20,000 addresses in 1.4 MB of its tables at each start, and every program would have its own copy of them.
# Rosetta sits there, too. Without the two `defsym`, the C library's start code goes through all of FEX's tables for
# exceptions, which FEX doesn't have.
RUN cmake -S /src -B /build -G Ninja \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DCMAKE_CXX_SCAN_FOR_MODULES=OFF \
      -DCMAKE_EXE_LINKER_FLAGS='-static -Wl,--image-base=0x800000000000 -Wl,--defsym=__register_frame_info=0 -Wl,--defsym=__deregister_frame_info=0' \
      -DUSE_LINKER=lld -DENABLE_LTO=TRUE -DTUNE_CPU=apple-m1 -DTUNE_ARCH=generic \
      -DBUILD_TESTING=FALSE -DBUILD_FEXCONFIG=FALSE -DENABLE_CCACHE=FALSE -DENABLE_GDB_SYMBOLS=FALSE -DENABLE_OFFLINE_TELEMETRY=FALSE \
      -DOVERRIDE_VERSION=FEX-2612.1 -DOVERRIDE_HASH=0 && \
    ninja -C /build FEX && \
    mkdir /out && llvm-strip -o /out/fex /build/Bin/FEX && chmod 755 /out/fex
# What it contains and under which terms. The last two are the libraries of C and C++.
RUN cd /src && for f in LICENSE External/*/LICENSE* External/*/COPYING* External/*/LICENCE* Source/Common/cpp-optparse/LICENSE* \
        /usr/share/doc/libc6-dev/copyright /usr/share/doc/libstdc++-14-dev/copyright; do \
      [ ! -f "$f" ] || printf '== %s\n\n%s\n\n' "$f" "$(cat "$f")"; \
    done > /out/fex-licences.txt && test -s /out/fex-licences.txt

FROM scratch
COPY --from=build /out /
