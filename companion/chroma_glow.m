// ChromaGlow. Logic brings the plug-in (MADSP's CMLSaturationShell, number 0x141) and its networks for x86-64 as well, but the list of its plug-ins has it only where the
// machine's processor is Apple's. The networks run in BNNSGraph (work/r536/nn/lb_graph.c, Accelerate), on the audio thread, so what counts is that this is there and that the
// processor can do it (AVX2 and FMA). The list is a table of a fixed length; its entry for a plug-in of GarageBand for iOS (0x11b, use 0x40), which Logic never asks for, gives
// its place in memory. The file on disk stays as it is. LB_NO_CHROMA_GLOW=1: as on an Intel Mac. LB_TRACE_CHROMA_GLOW=1: what was done.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
typedef struct { uint64_t uses; void *(*make)(void); uint64_t number, kind; } plug_in;
enum { LOGIC = 8, ANY = 1, PHONE = 0x40, CHROMA_GLOW = 0x141, TRACK_EQ = 0x11b, MOST = 193 };
__attribute__((constructor)) static void install(void) { // (MADSP belongs to the launch; the list is read when the audio engine starts)
    if (getenv("LB_NO_CHROMA_GLOW")) return; const char *why = NULL; int place = -1;
    plug_in *list = dlsym(RTLD_DEFAULT, "_ZN13CDSPLibLoader10m_sPlugTabE"); void *(*make)(void) = dlsym(RTLD_DEFAULT, "_Z29NewInstanceCMLSaturationShellv");
    unsigned a = 7, b = 0, c = 0, d = 0, f = 1; __asm__("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d)); { unsigned x = 1, y, z = 0, w; __asm__("cpuid" : "+a"(x), "=b"(y), "+c"(z), "=d"(w)); f = z >> 12 & 1; }
    if (list == NULL || make == NULL) why = "the plug-in is not there"; else if (dlsym(RTLD_DEFAULT, "BNNSGraphContextExecute_v2") == NULL) why = "BNNSGraph is not there"; else if (!(b >> 5 & 1) || !f) why = "no AVX2 or FMA";
    for (int i = 0; !why && i < MOST; i++) { if (list[i].number == CHROMA_GLOW) why = "it is in the list already"; if (list[i].number == TRACK_EQ && list[i].uses == PHONE) place = i; }
    if (!why && place < 0) why = "no place in the list";
    if (!why) {
        const uintptr_t page = 4096, from = (uintptr_t) (list + place) & ~(page - 1), to = ((uintptr_t) (list + place + 1) + page - 1) & ~(page - 1);
        if (mprotect((void *) from, to - from, PROT_READ | PROT_WRITE) != 0) why = "the list cannot be written";
        else { list[place] = (plug_in) {LOGIC | ANY, make, CHROMA_GLOW, 0}; mprotect((void *) from, to - from, PROT_READ); }
    }
    if (getenv("LB_TRACE_CHROMA_GLOW")) fprintf(stderr, "LB_CHROMA_GLOW %s\n", why ? why : "in the list of plug-ins");
}
