// race.c <libswiftCore> <rounds>: one thread stores an `any P` with the library's own code (initializeWithTake, one witness table), another
// waits for its type and looks at the object, as `Optional<any P>` readers do. Counts types without an object. (Linux, x86-64.)
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
enum { N = 1 << 16 };
struct any { volatile uint64_t v[5]; uint64_t pad[3]; } __attribute__((aligned(64)));
static struct any *cells; static volatile long at = -1, seen = -1; static long torn, rounds; static void *(*take)(void *, const void *);
static void *reader(void *x) {
  for (long i = 0; i < rounds; i++) {
    struct any *c = &cells[i % N];
    while (!c->v[3]) ;
    if (!c->v[0]) torn++;
    c->v[3] = 0; c->v[0] = 0; seen = i;
  }
  return 0;
}
int main(int n, char **a) {
  FILE *f = fopen(a[1], "rb"); static unsigned char code[32]; fseek(f, 0x3EFF20, SEEK_SET); if (fread(code, 1, 32, f) != 32) return 2;
  unsigned char *p = mmap(0, 4096, 7, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0); memcpy(p, code, 32); take = (void *)p;
  rounds = atol(a[2]); cells = aligned_alloc(64, N * sizeof *cells); memset(cells, 0, N * sizeof *cells);
  static uint64_t src[5] = {0x1111, 0, 0, 0x2222, 0x3333}; pthread_t t; pthread_create(&t, 0, reader, 0);
  for (long i = 0; i < rounds; i++) { while (seen < i - 1) ; take((void *)&cells[i % N], src); }
  pthread_join(t, 0); printf("%ld of %ld without an object\n", torn, rounds); return 0;
}
