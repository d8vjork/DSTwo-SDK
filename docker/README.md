# ds2sdk plugin compiler (Docker)

A containerized, reproducible toolchain for building **DSTwo homebrew plugins
(`.plg`)** from this SDK. The image bundles:

- a **soft-float `mipsel-unknown-elf` GCC 13.2 + newlib** cross-toolchain, built
  from source with crosstool-NG (o32 / MIPS32 / little-endian / **soft-float**,
  matching the FPU-less Ingenic JZ4740 and the SDK's prebuilt `libds2*.a`). newlib
  (not glibc) links cleanly into a bare-metal `-nostdlib` image — glibc's static
  `libc.a` is PIC/abicalls and won't;
- the `ds2sdk` itself at `/opt/ds2sdk`;
- `makeplug` + `ds2_firmware.dat` (the `.bin`→`.plg` packer), with 32-bit x86
  runtime support so the legacy `makeplug` binary runs;
- the **`ds2-build`** helper on `PATH`.

## Why a custom toolchain?

The SDK's original GCC 4.1.2 "nopic" toolchain isn't bundled, and Debian's stock
`gcc-mipsel-linux-gnu` is **hard-float only** — it has no soft-float `libgcc`, so
any float or 64-bit-division helper it links would execute FPU instructions that
**crash on the FPU-less JZ4740**. So the image compiles a correct soft-float
toolchain from source. This happens once, at image-build time (~30-45 min for the
newlib build); it is cached afterwards.

## Build the image

```bash
# from the SDK root (the dir containing the Dockerfile)
docker build -t ds2sdk .
```

The first build is slow (it compiles GCC + newlib). It is cached afterwards;
editing the SDK or your project does not rebuild the toolchain.

## Compile a plugin

Mount your project at `/work` and call `ds2-build`:

```bash
docker run --rm -v "$PWD":/work ds2sdk \
    ds2-build -o myplug src/main.c src/foo.c
```

This produces `myplug.plg` (and `myplug.elf` for debugging) in your project dir.

`ds2-build` flags / env:

| Knob          | Default                  | Purpose                              |
|---------------|--------------------------|--------------------------------------|
| `-o <name>`   | (required)               | output plugin base name              |
| positional    | (required)               | one or more `.c` / `.cpp` / `.S`     |
| `OPT`         | `-O2`                    | optimization level                   |
| `CFLAGS_EXTRA`| empty                    | extra compile flags                  |
| `CROSS`       | `mipsel-unknown-elf-`    | toolchain prefix                     |
| `DS2SDK`      | `/opt/ds2sdk`            | SDK location inside the image        |

Then write a `<name>.ini` and copy `<name>.plg` + `<name>.ini` (+ optional icon
`.bmp`) into `_dstwoplug/` on the DSTwo microSD. See `../example/readme.txt`.

## Build the bundled example (smoke test)

```bash
docker run --rm -v "$PWD/example":/work ds2sdk \
    ds2-build -o demoplug src/main.c src/ds2_main.c src/bitmap.c src/wave.c
```

## Interactive shell / stock Makefiles

```bash
docker run --rm -it -v "$PWD":/work ds2sdk
```

The legacy toolchain path (`/opt/mipsel-4.1.2-nopic/bin`) and `mipsel-linux-*`
prefix the stock SDK Makefiles expect are symlinked to the real toolchain. Note
the stock `example/Makefile` hardcodes `OUTPUT_FORMAT`/flags from 2010; the
in-image SDK copy is patched for the modern toolchain, so prefer `ds2-build`.

## Compatibility shims (applied to the in-image SDK copy only)

The 2010 SDK predates this toolchain; the Dockerfile applies three small,
ABI-safe fixes to the SDK copy *inside the image* (the repo source is untouched):

1. **`struct _reent` rename** — the SDK's FAT headers define a private
   `struct _reent` (just `int _errno`) that collides with newlib's `<stdio.h>`.
   Renamed to `_ds2_reent` (struct tags aren't symbols; `_errno` stays at offset 0).
2. **`OUTPUT_FORMAT`** — `link.xn`'s `elf32-tradlittlemips` (old Linux-toolchain
   name) → `elf32-littlemips` (modern bare-metal name; same format, and exactly
   the format of the prebuilt `libds2*.a`).
3. **`ds2-newlib-compat.c`** — the prebuilt `libds2a.a` was glibc-compiled and
   references `__ctype_b_loc`, `__rawmemchr`, and `stdout`/`stderr`. This shim
   supplies them (with a correct glibc-layout ctype table), plus a private
   `sbrk`/`_sbrk` over a static heap so newlib's heap stub — which makes a
   gp-relative reference to the far `end` symbol that overflows — isn't linked.

## Notes & caveats

- **ABI:** the toolchain is o32 soft-float to match the 2010 prebuilt
  `libds2a.a` / `libds2b.a`. Do not pass `-mhard-float`.
- `ds2-build` links `... libds2a.a libds2b.a <compat.o> -lc -lm -lgcc -lnosys`.
  The SDK's own `printf`/allocator win by link order; newlib supplies the
  string/ctype/format helpers.
- **Verified:** the bundled `demoplug` example compiles, links, and packs to a
  valid `.plg` (MIPS32, little-endian, o32, soft-float, entry `0x80002000`).
- **Not yet hardware-tested.** A clean link is necessary but not sufficient proof
  of correctness on-device; verify new plugins on real hardware or an emulator.
