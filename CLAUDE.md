# CLAUDE.md — ds2sdk

SDK for writing **homebrew "plugins" (`.plg`) for the Supercard DSTwo** Nintendo DS
flashcard. This is `ds2sdk 0.12beta` (2010), the official low-level SDK from the DSTwo
vendor. Use it as the base for experimental DSTwo homebrew projects.

## The big idea: code runs on the DSTwo, not the DS

The DSTwo has its own **Ingenic JZ4740 SoC** (a MIPS32 CPU, ~360–400 MHz, with RAM,
audio DAC, SD/MMC controller). A plugin is a bare-metal MIPS program that runs on *that*
CPU and takes over the cartridge hardware. The Nintendo DS itself is reduced to a dumb
terminal: it just **displays the framebuffers, plays the audio, and reports key/touch
input** that the DSTwo streams to it. So you are not limited by the DS's ARM CPU or 4 MB
of RAM — you have the DSTwo's resources instead.

There is **no operating system**. `version` notes "this version do not employ any OS".
Your plugin is statically linked, bare-metal, and runs from a fixed load address.

## Architecture / layers

- **`libds2b.a`** — closed/prebuilt **hardware abstraction layer** (HAL): video, audio,
  input, RTC, power, CPU clock, timers, DMA, MMC. Source for its base lives in
  `libsrc/base/` but it ships prebuilt (`lib/libds2b.a`, also `libsrc/base/libds2b.a`).
  This is the `ds2io_*` / `ds2_*` API.
- **`libds2a.a`** — **open-source support libs** built from `libsrc/`: FAT filesystem
  (`fs/`), text console (`console/`), key/input helpers (`key/`), and `zlib/`. Rebuilt by
  `make -C libsrc`.
- **`include/`** — public headers. **`libsrc/<sub>/*.h`** — headers for the support libs
  (e.g. `key.h`, `console.h` are also surfaced via `include/`).

## Key APIs (read the headers — they are the docs)

- `include/ds2io.h` — **the core HAL.** Screen is **256×192**, 16-bit **RGB15** pixels
  (`RGB15(r,g,b)` macro, each channel 0–31, bit 15 always set). Framebuffers exposed as
  `up_screen_addr` / `down_screen_addr` (`void*`, cast to `unsigned short*`). Double
  buffered: draw, then `ds2_flipScreen(UP_SCREEN|DOWN_SCREEN|DUAL_SCREEN, done)`.
  `ds2_clearScreen`. Audio is fixed **44.1 kHz stereo 16-bit** via `ds2io_init` (or
  `ds2io_initb` for other rates); `ds2_getAudiobuff` / `ds2_updateAudio` /
  `ds2_checkAudiobuff`. Power/brightness/backlight/volume/RTC, `ds2_plug_exit()` (return
  to DSTwo menu), `ds2_shutdown()`, suspend/wakeup, `ds2_getrawInput`.
- `key.h` (`libsrc/key/`) — `getKey()` (edge-detected press), `getKey1()` (press/hold/
  release detail), `getInput(struct key_buf*)` (keys + touch x/y). `KEY_*` bitmask enum is
  in `ds2io.h` (`KEY_A`, `KEY_TOUCH`, `KEY_LID`, …).
- `fs_api.h` — FAT access. Two flavors: native `fat_*` functions, and **POSIX-style
  aliases** (`fopen`→`fat_fopen`, `opendir`/`readdir`/`stat`/`mkdir`/…) via `#define`.
  Paths use a **drive prefix and no trailing slash**: `"fat:"`, `"fat:/dir"`,
  `"fat1:/_dstwoplug"` (the user's SD card). `MAX_PATH` is 512.
- `ds2_malloc.h` — heap. **`malloc`/`free`/`calloc`/`realloc` are `#define`d to
  `Drv_alloc`/`Drv_deAlloc`/…** Also overrides C++ `new`/`delete`. Don't expect a libc
  heap; this is the SDK's allocator over the JZ4740 RAM.
- `ds2_cpu.h` — `ds2_setCPUclocklevel(0..13)` (higher = faster, more power), `udelay`/
  `mdelay`, cache ops (`__dcache_writeback_all`, …), interrupt control (`sti`/`cli`,
  `spin_lock_irqsave`/`spin_unlock_irqrestore`).
- `ds2_timer.h` — `initTimer(channel 0|1, period_us, handler, arg)`, `runTimer`,
  `getSysTime()` (unit 42.667 µs).
- `console.h` — `ConsoleInit(...)` then `printf`/`cprintf` render text to a screen.
  **`printf` output goes to the console screen, not a UART you can read** — it's your
  on-device debug view (the example puts it on the up screen).

## Program entry & lifecycle

Linker entry is `_start` (`specs/start.S`), which sets up the runtime and calls
**`ds2_main()`**. The example's `ds2_main()` (`example/src/ds2_main.c`) does the standard
init sequence — replicate this in new projects:

```c
ds2io_init(1024);                                   // video+audio, arg = audio buffer samples (128..4096, ×128)
ConsoleInit(WHITE_COLOR, BLACK_COLOR, UP_SCREEN, 10);// optional: printf console
fat_init();                                          // filesystem
main(0, 0);                                          // your entry; signature is void main(int, char**)
```

A plugin should not `return` into the void — loop, then `ds2_plug_exit()` to go back to
the DSTwo menu.

## Build & packaging pipeline

1. **Cross-compile** each source with `mipsel-linux-gcc` to objects, link with
   `-nostdlib -static -T specs/link.xn` against `start.o`, your objects, then
   `lib/libds2a.a lib/libds2b.a -lc -lm -lgcc`. Output an ELF.
2. **`objcopy -O binary app.elf app.bin`** — flatten to a raw binary.
3. **`tools/makeplug app.bin out.plg`** — wrap the binary into the `.plg` plugin format.
   `tools/ds2_firmware.dat` **must be present in the working dir** (makeplug reads it).
   `makeplug` is a prebuilt **x86 (32-bit) Linux** ELF.
4. **Write a `<name>.ini`** describing the plugin (see `example/demoplug.ini`):
   ```ini
   [plug setting]
   icon=fat1:/_dstwoplug/<name>.bmp   ; optional, else default icon
   name=MY PLUGIN
   ```
5. **Deploy**: copy `<name>.plg`, `<name>.ini` (and the icon `.bmp` if used) into the
   **`_dstwoplug/`** directory on the DSTwo's microSD card. The DSTwo menu scans `.ini`
   files and lists the plugins.

`example/Makefile` is the reference build (study it before writing your own). Top-level
`make` runs `gcc` (unpack toolchain) → `libsrc` (build `libds2a.a`) → `example`.

### Recommended: build inside the Docker image (no toolchain hunting)

The easiest and reproducible way to compile is the bundled container — see
**`Dockerfile`** and **`docker/README.md`**:

```bash
docker build -t ds2sdk .                                   # once (~30-45 min: builds the toolchain)
docker run --rm -v "$PWD":/work ds2sdk ds2-build -o myplug src/main.c
```

The image builds a modern **soft-float `mipsel-unknown-elf` GCC 13.2 + newlib**
toolchain from source (crosstool-NG, o32/MIPS32/little-endian/soft-float) and ships the
**`ds2-build`** helper (`docker/ds2-build`) that compiles → links → `objcopy` →
`makeplug` in one step. It also runs the 32-bit x86 `makeplug` (via `libc6:i386`) and
symlinks the legacy `/opt/mipsel-4.1.2-nopic/bin` + `mipsel-linux-*` names so the stock
Makefiles work too. **When changing build flags, edit `docker/ds2-build` — it is the
source of truth for the container build**, and keep it in sync with `example/Makefile`.

Three small, ABI-safe compatibility shims (applied only to the SDK copy *inside* the
image — the repo source is untouched) bridge the 2010 SDK to the modern toolchain:
1. the SDK's private `struct _reent` (in the FAT headers) is renamed to `_ds2_reent`
   so it stops colliding with newlib's `<stdio.h>` `struct _reent`;
2. the linker script's `OUTPUT_FORMAT("elf32-tradlittlemips")` is renamed to the
   modern BFD name `elf32-littlemips` (identical format; what the prebuilt libs are);
3. `docker/ds2-newlib-compat.c` supplies the few glibc symbols the prebuilt
   (glibc-compiled) `libds2a.a` references — `__ctype_b_loc`, `__rawmemchr`,
   `stdout`/`stderr` — plus a private `sbrk`/`_sbrk` so newlib's heap stub (which
   makes a gp-relative reference to the far `end` symbol) is not pulled in.
Verified: the bundled `demoplug` example compiles, links, and packs to a `.plg`
(MIPS32, little-endian, o32, soft-float). Not yet tested on real hardware.

### Toolchain background (why the container builds its own)

- The SDK was designed for **`mipsel-linux-gcc` 4.1.2 "nopic"** (prefix `mipsel-linux-`,
  expected at **`/opt/mipsel-4.1.2-nopic/bin`** — all stock Makefiles hardcode `CROSS :=
  /opt/mipsel-4.1.2-nopic/bin/`). That tarball (`gcc/mipsel-4.1.2-nopic.tar.bz2`,
  referenced by `gcc/Makefile`) is **missing from this checkout** and there's no MIPS
  cross-compiler on this machine.
- **Debian's stock `gcc-mipsel-linux-gnu` will NOT work**: it is hard-float-only (no
  soft-float `libgcc`/glibc), so it emits FPU instructions that crash on the FPU-less
  JZ4740. This was verified. Hence the container builds a soft-float toolchain instead.
- **Canonical compile flags** (match these for ABI compatibility with the prebuilt libs):
  ```
  -mips32 -O3 -mno-abicalls -fno-pic -fno-builtin -fno-exceptions
  -ffunction-sections -mlong-calls -fomit-frame-pointer -msoft-float -G 4
  ```
  Note **`-msoft-float`**: the JZ4740 has no usable FPU from the SDK's view — all FP is
  software-emulated, so it's slow. Prefer fixed-point / integer math in hot paths.

## Memory map (`specs/link.xn`)

- RAM region: origin **`0x80000000`**, length **32 MB** (kseg0).
- `.text` placed at **`0x80002000`**. Then `.data`, `.sbss`/`.bss`. `_freemem` marks the
  end of BSS (start of the dynamic heap / stack region). Small-data (`-G 4`) via `_gp`.

## Gotchas & conventions

- **No `printf` (or anything slow) inside interrupt handlers.** Global interrupts are
  disabled in the handler; the HAL's video/audio/input streaming to the NDS is suspended
  meanwhile, so a slow handler can hang the DS. See the comment block above
  `timerhandle` in `example/src/main.c`. Forcing `sti()` is fragile (re-entrancy →
  stack overflow).
- **Cache coherency is manual.** When you DMA or hand buffers to hardware, write back /
  invalidate caches (`__dcache_writeback_all`, `_dcache_wback_inv`) as needed.
- Default to **fixed-point**; soft-float is a real cost on this CPU.
- `make clean && make` in `libsrc` regenerates `libds2a.a` and copies it to `lib/`.
  `libds2b.a` (the HAL) is **prebuilt — do not expect to rebuild it from full source**.
- Known rough edges in the shipped Makefiles, fix in copies rather than fighting them:
  `gcc/Makefile` unpacks to **`/ppt`** (a typo for `/opt`); `example/Makefile`'s
  `$(EXTLIBS)` rule runs `make -C ../source/` (should be `../libsrc`). These don't bite
  if `lib/libds2a.a` and `lib/libds2b.a` already exist.
- `include/ds2io.h.bak` and `lib/libds2a.a1` are stale leftovers — ignore.

## Repo layout

```
include/   public HAL + support headers (ds2io.h, ds2_cpu.h, fs_api.h, key, console, ...)
lib/       prebuilt static libs: libds2a.a (support), libds2b.a (HAL)
libsrc/    source for libds2a.a (fs, console, key, zlib) + base/ (HAL base, prebuilt .a)
specs/     link.xn (linker script), start.S (crt0 → ds2_main)
tools/     makeplug (.bin → .plg wrapper, x86 ELF) + ds2_firmware.dat (required data)
gcc/       Makefile that unpacks the cross-toolchain tarball (tarball not present)
example/   demoplug: full reference app (file browser + BMP viewer + WAV player) + Makefile
Dockerfile        multi-stage: builds the soft-float toolchain, then a slim compiler image
.dockerignore
docker/    ds2-build (the compile→link→makeplug helper), ds2.ctng.defconfig
           (crosstool-NG config), README.md (container usage)
```

## Starting a new experimental plugin

Copy `example/` as a skeleton: keep `ds2_main.c` (init sequence) and the Makefile,
replace `main.c`. Adjust `SRC`, the output names, the `.plg`/`.ini` names, and the
`_dstwoplug` deploy step. The example demonstrates framebuffer drawing, an 8×8 bitmap
font (`drawstring`/`drawfont`), the FAT file browser, BMP loading (`bitmap.c`,
24/16-bit → RGB15), and WAV playback (`wave.c`) — mine it for patterns.

## Project conventions (per global instructions)

- This is a C / bare-metal MIPS project; the global "default to Bun" rule does **not**
  apply here. There is no Node toolchain.
- Plan files live in a gitignored `.claude/plans/`; out-of-scope ideas go to
  `PLAN_EXTRAS.md`, discovered gaps/bugs to `CURRENT_ISSUES.md` at the repo root.
- This dir is a gitlink inside the `/srv/workspaces/shared` umbrella repo — commit here,
  inside the project. Never `git push` or add a co-author trailer unless asked.
