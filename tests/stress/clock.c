// clock THREADS SECONDS [early]: checks that time never runs backwards, also from one CPU to another.
//
// Each thread notes the latest time that any of them saw, then looks at the clock, which has to show that time
// or a later one. A CPU that looks at its clock before it's done with the instructions before that fails this.
// `early` does that on purpose, to show that this program notices.
#define _GNU_SOURCE
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

static _Atomic uint64_t latest[3];
static _Atomic long wrong, looks;
static _Atomic int stop;
static int early;

static uint64_t look(int way) {
  struct timespec t;
  if (early) {
#ifdef __aarch64__
    uint64_t v;
    __asm__ volatile("mrs %0, cntvct_el0" : "=r"(v));
    return v;
#endif
  }
  // Programs read it themselves, or ask Linux. Linux reads it in the same way, and has its own notes about it.
  if (way == 0) clock_gettime(CLOCK_MONOTONIC, &t);
  else if (way == 1) syscall(SYS_clock_gettime, CLOCK_MONOTONIC, &t);
  else clock_gettime(CLOCK_MONOTONIC_RAW, &t);
  return t.tv_sec * 1000000000ull + t.tv_nsec;
}

static void *run(void *argument) {
  unsigned seed = (uintptr_t)argument;
  long count = 0, bad = 0;
  while (!stop) {
    for (int i = 0; i < 1000; i++, count++) {
      int way = early ? 0 : rand_r(&seed) % 8 ? rand_r(&seed) % 2 * 2 : 1;
      // The first two are the same clock.
      _Atomic uint64_t *seen = &latest[way == 2 ? 2 : 0];
      uint64_t before = atomic_load_explicit(seen, memory_order_acquire), now = look(way);
      if (now < before && !bad++ && !early) fprintf(stderr, "WRONG: %llu after %llu, way %d\n", (unsigned long long)now, (unsigned long long)before, way);
      while (now > before && !atomic_compare_exchange_weak(seen, &before, now)) {}
    }
  }
  looks += count;
  wrong += bad;
  return 0;
}

int main(int count, char **words) {
  if (count < 3) return 2;
  int threads = atoi(words[1]);
  early = count > 3 && !strcmp(words[3], "early");
  pthread_t all[256];
  for (int i = 0; i < threads; i++) pthread_create(&all[i], 0, run, (void *)(uintptr_t)(i + 1));
  sleep(atoi(words[2]));
  stop = 1;
  for (int i = 0; i < threads; i++) pthread_join(all[i], 0);
  printf("%ld wrong of %ld looks at the clock\n", wrong, looks);
  return wrong != 0;
}
