// The Mastering Assistant's button "Excite" (and every other change that makes it fade out and in) stays silent for good while the character is "Clean". Its chain has a manager
// for the networks of the other characters, and that gets its first network when the plug-in is made; the audio thread takes a network over when it first runs one, which "Clean"
// never does. CAutoMaster::ProcessInputBufferFadeIn mutes for as long as the manager says that a change of network is pending, so it mutes for ever. A first network needs no fade:
// MLModelProcessor::ProcessModel takes it over at the start of the block when nothing ran before. So a change counts as pending only where a network is in use that it replaces.
// The answer is changed in memory, in the manager's table of functions, after a check that the code is the one that is known; the file on disk stays as it is.
// LB_NO_MASTERING_SWAP=1: as before. LB_TRACE_MASTERING_SWAP=1: what was done.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
enum { PROCESSOR = 0x38, IN_USE = 0x68, IN_USE_END = 0x70, PENDING_SLOT = 10 };
static _Bool (*pending)(void *manager);
static _Bool pendingBehindAnother(void *manager) {
    if (!pending(manager)) return 0;
    const char *processor = *(const char **) ((char *) manager + PROCESSOR);
    for (void *volatile *model = *(void **const *) (processor + IN_USE), *volatile *end = *(void **const *) (processor + IN_USE_END); model < end; model++) if (*model != NULL) return 1;
    return 0;
}
__attribute__((constructor)) static void install(void) { // (MADSP belongs to the launch)
    if (getenv("LB_NO_MASTERING_SWAP")) return; const char *why = NULL;
    static const unsigned char asks[] = {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x7f, 0x38, 0x48, 0x8b, 0x07, 0x5d, 0xff, 0x60, 0x40}, swaps[] = {0x48, 0x8b, 0x47, 0x68, 0x48, 0x39, 0x47, 0x70};
    void **table = dlsym(RTLD_DEFAULT, "_ZTV14MLModelManager"), *function = dlsym(RTLD_DEFAULT, "_ZN14MLModelManager13IsSwapPendingEv"), *swap = dlsym(RTLD_DEFAULT, "_ZN16MLModelProcessor10SwapModelsEv");
    if (table == NULL || function == NULL || swap == NULL) why = "the manager is not there";
    else if (table[PENDING_SLOT] != function || memcmp(function, asks, sizeof asks) != 0 || memcmp(swap, swaps, sizeof swaps) != 0) why = "the code is another one";
    if (!why) {
        const uintptr_t page = 4096, from = (uintptr_t) (table + PENDING_SLOT) & ~(page - 1);
        if (mprotect((void *) from, page, PROT_READ | PROT_WRITE) != 0) why = "the table cannot be written";
        else { pending = (_Bool (*)(void *)) function; table[PENDING_SLOT] = (void *) pendingBehindAnother; mprotect((void *) from, page, PROT_READ); }
    }
    if (getenv("LB_TRACE_MASTERING_SWAP")) fprintf(stderr, "LB_MASTERING_SWAP %s\n", why ? why : "answered here");
}
