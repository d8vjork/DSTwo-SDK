# ds2sdk — DSTwo homebrew plugin compiler
#
# Turns C/C++/asm sources into a DSTwo `.plg` plugin. The DSTwo runs an Ingenic
# JZ4740 (MIPS32, little-endian, NO FPU), so everything must be o32 soft-float.
#
# Stage 1 builds a modern soft-float mipsel cross-toolchain from source with
# crosstool-NG (GCC 13.2 + newlib, soft-float/o32/mips32, mipsel-unknown-elf),
# because the SDK's original GCC 4.1.2 "nopic" toolchain is not bundled and
# Debian's stock mipsel GCC is hard-float-only (would emit illegal FPU ops on the
# FPU-less JZ4740). newlib (not glibc) is used because it links cleanly into a
# bare-metal -nostdlib image; glibc's static libc.a is PIC/abicalls and won't.
# Stage 2 is a slim image with that toolchain, the SDK, and the ds2-build helper.
#
# Build:   docker build -t ds2sdk .            (toolchain build is ~45-60 min, once)
# Compile: docker run --rm -v "$PWD":/work ds2sdk ds2-build -o myplug src/main.c
# Shell:   docker run --rm -it -v "$PWD":/work ds2sdk

# ----------------------------------------------------------------------------
# Stage 1: build the soft-float mipsel-unknown-elf toolchain
# ----------------------------------------------------------------------------
FROM debian:bookworm-slim AS toolchain

ARG DEBIAN_FRONTEND=noninteractive
ARG CTNG_VERSION=crosstool-ng-1.26.0

RUN apt-get update && apt-get install -y --no-install-recommends \
        gcc g++ make bison flex texinfo help2man gawk libtool-bin automake \
        libncurses-dev python3 rsync unzip wget xz-utils bzip2 git patch file \
        gperf ca-certificates && \
    rm -rf /var/lib/apt/lists/*

# Build and install crosstool-NG itself.
RUN git clone --depth 1 -b ${CTNG_VERSION} \
        https://github.com/crosstool-ng/crosstool-ng.git /tmp/ctng && \
    cd /tmp/ctng && ./bootstrap && ./configure --prefix=/usr/local && \
    make -j"$(nproc)" && make install && rm -rf /tmp/ctng

# crosstool-NG refuses to run as root; build as an unprivileged user.
RUN useradd -m builder && mkdir -p /opt/ds2-toolchain && chown builder /opt/ds2-toolchain
COPY docker/ds2.ctng.defconfig /home/builder/defconfig
USER builder
WORKDIR /home/builder/build
RUN DEFCONFIG=/home/builder/defconfig ct-ng defconfig && ct-ng build
# Toolchain is now installed at /opt/ds2-toolchain (prefix: mipsel-unknown-elf-)

# ----------------------------------------------------------------------------
# Stage 2: runtime compiler image
# ----------------------------------------------------------------------------
FROM debian:bookworm-slim

ARG DEBIAN_FRONTEND=noninteractive

# i386 runtime is required because `makeplug` is a 32-bit x86 ELF.
RUN dpkg --add-architecture i386 && \
    apt-get update && apt-get install -y --no-install-recommends \
        make file ca-certificates libc6:i386 && \
    rm -rf /var/lib/apt/lists/*

COPY --from=toolchain /opt/ds2-toolchain /opt/ds2-toolchain

# Bridge the legacy toolchain location/prefix the stock SDK Makefiles hardcode
# (CROSS := /opt/mipsel-4.1.2-nopic/bin/, prefix mipsel-linux-) onto the
# crosstool-NG binaries, so `make` in example/ and libsrc/ works unchanged.
RUN mkdir -p /opt/mipsel-4.1.2-nopic/bin && \
    for t in gcc g++ ld ar as nm objcopy objdump strip ranlib; do \
        ln -sf "/opt/ds2-toolchain/bin/mipsel-unknown-elf-$t" \
               "/opt/mipsel-4.1.2-nopic/bin/mipsel-linux-$t"; \
    done

ENV DS2SDK=/opt/ds2sdk
ENV PATH="/opt/ds2-toolchain/bin:/opt/mipsel-4.1.2-nopic/bin:${PATH}"

COPY . /opt/ds2sdk

# newlib compatibility shim: the SDK's FAT headers define their own private
# `struct _reent` (just an `int _errno`, used only inside the prebuilt fs lib),
# which collides with newlib's `struct _reent` when a source includes <stdio.h>.
# Rename the SDK's tag to `_ds2_reent`. This is ABI-safe — struct tags are not
# symbols and `_errno` stays at offset 0 — and is applied only to the SDK copy
# inside the image, leaving the repo source untouched.
RUN find /opt/ds2sdk/include /opt/ds2sdk/libsrc/fs -name '*.h' -o -name '*.c' \
        | xargs grep -l 'struct _reent' 2>/dev/null \
        | xargs -r sed -i 's/struct _reent/struct _ds2_reent/g'

# The linker script forces OUTPUT_FORMAT("elf32-tradlittlemips") — the old
# Linux-toolchain BFD name. Modern bare-metal binutils calls the identical format
# "elf32-littlemips" (which is exactly the format of the prebuilt libds2*.a), so
# rename it to match. Patched only in the image; repo source is left untouched.
RUN sed -i 's/elf32-tradlittlemips/elf32-littlemips/g' /opt/ds2sdk/specs/link.xn

# Precompile the glibc→newlib compatibility shim that supplies the few glibc
# symbols the prebuilt libds2a.a references (__ctype_b_loc/__rawmemchr/stdout/stderr).
# ds2-build links /opt/ds2-compat.o into every plugin.
RUN mipsel-unknown-elf-gcc -mips32 -mabi=32 -EL -O2 -mno-abicalls -fno-pic \
        -fno-builtin -fno-exceptions -msoft-float -G 4 \
        -c /opt/ds2sdk/docker/ds2-newlib-compat.c -o /opt/ds2-compat.o

RUN chmod +x /opt/ds2sdk/tools/makeplug && \
    install -m 0755 /opt/ds2sdk/docker/ds2-build /usr/local/bin/ds2-build

WORKDIR /work
CMD ["bash"]
