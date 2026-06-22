/*
 * ds2-newlib-compat.c — glibc→newlib compatibility shim for ds2sdk.
 *
 * The SDK's prebuilt libds2a.a was compiled in 2010 against a glibc "mipsel-linux"
 * toolchain, so it baked in references to a handful of glibc-internal symbols. This
 * image uses a newlib toolchain (newlib links cleanly into a bare-metal -nostdlib
 * image; glibc's static libc.a does not), which does not provide those symbols.
 * This file defines exactly the missing ones. ds2-build links it into every plugin.
 *
 * Missing symbols (the complete set, confirmed by link): __ctype_b_loc,
 * __rawmemchr, stdout, stderr.
 */
#include <ctype.h>

/* glibc ctype bit layout (glibc bits/ctype.h). The prebuilt code masks the table
 * entries with these exact constants, so the table must use the same layout. */
#define _ISbit(bit) ((bit) < 8 ? ((1 << (bit)) << 8) : ((1 << (bit)) >> 8))
enum {
	G_ISupper  = _ISbit(0),  G_ISlower  = _ISbit(1),
	G_ISalpha  = _ISbit(2),  G_ISdigit  = _ISbit(3),
	G_ISxdigit = _ISbit(4),  G_ISspace  = _ISbit(5),
	G_ISprint  = _ISbit(6),  G_ISgraph  = _ISbit(7),
	G_ISblank  = _ISbit(8),  G_IScntrl  = _ISbit(9),
	G_ISpunct  = _ISbit(10), G_ISalnum  = _ISbit(11)
};

/* glibc's __ctype_b_loc() returns a pointer to a table indexable from -128..255. */
static unsigned short g_ctype[384];
static const unsigned short *g_ctype_ptr;
static int g_ctype_ready;

static void build_ctype(void)
{
	int i;
	for (i = 0; i < 256; i++) {
		unsigned short f = 0;
		/* classify with newlib's ctype, store in glibc's bit layout */
		if (isupper(i))  f |= G_ISupper;
		if (islower(i))  f |= G_ISlower;
		if (isalpha(i))  f |= G_ISalpha;
		if (isdigit(i))  f |= G_ISdigit;
		if (isxdigit(i)) f |= G_ISxdigit;
		if (isspace(i))  f |= G_ISspace;
		if (isprint(i))  f |= G_ISprint;
		if (isgraph(i))  f |= G_ISgraph;
		if (isblank(i))  f |= G_ISblank;
		if (iscntrl(i))  f |= G_IScntrl;
		if (ispunct(i))  f |= G_ISpunct;
		if (isalnum(i))  f |= G_ISalnum;
		g_ctype[128 + i] = f;
	}
	g_ctype_ptr = &g_ctype[128];
	g_ctype_ready = 1;
}

const unsigned short **__ctype_b_loc(void)
{
	if (!g_ctype_ready)
		build_ctype();
	return &g_ctype_ptr;
}

/* glibc's __rawmemchr: like memchr but assumes the byte is present. */
void *__rawmemchr(const void *s, int c)
{
	const unsigned char *p = (const unsigned char *)s;
	while (*p != (unsigned char)c)
		p++;
	return (void *)p;
}

/* fat_fprintf() in the prebuilt lib references these FILE* globals. The example
 * never calls it; provide non-null placeholders so the link resolves. (Declared
 * as void* — stdout/stderr are macros in newlib's <stdio.h>, not real symbols.) */
static char ds2_dummy_file[256];
void *stdout = ds2_dummy_file;
void *stderr = ds2_dummy_file;

/*
 * Our own _sbrk over a static heap. This overrides libnosys's sbrk.o, whose
 * version addresses the linker symbol `end` with a gp-relative (GPREL16) reloc
 * that overflows in this large bare-metal image. The SDK uses its own allocator
 * (Drv_alloc), so newlib's malloc/_sbrk is only incidental; a small static heap
 * is plenty. The other newlib syscall stubs still come from -lnosys.
 */
static char ds2_newlib_heap[64 * 1024];
static char *ds2_newlib_brk = ds2_newlib_heap;

void *_sbrk(int incr)
{
	char *prev = ds2_newlib_brk;
	if (incr < 0 || prev + incr > ds2_newlib_heap + sizeof(ds2_newlib_heap))
		return (void *)-1;
	ds2_newlib_brk += incr;
	return prev;
}

/* Define plain sbrk too: libnosys's sbrk.o (which we are replacing) provides
 * `sbrk`, not `_sbrk`, and is what actually references the far `end` symbol. */
void *sbrk(int incr)
{
	return _sbrk(incr);
}
