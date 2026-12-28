// Makes the disk as a power cut would have left it, at many moments of a recording by record.c, and has a script check
// each one. For tests/power.sh. It runs in a container with a lot of memory in FOLDER.
//
//   replay RECORDING FOLDER CUTS WORKERS SEED FORGET SCRIPT [ARG]...
//
// With KEEP=FOLDER, a few of the disks stay there.
//
// A flush keeps what had ended before it began in front of what began after it had ended. So a cut between two flushes
// leaves everything from before the first one, and any part of what began before the second one ended. macOS and the
// drive write blocks of 4 KB, in any order.
//
// Whatever a program was told is saved has to be there, too. Only a flush that waited for the drive makes sure of that. So
// the script finds in the file TOLD what programs had heard at the latest moment for a cut: just before the next flush of
// that kind ended.
//
// FORGET is for testing the test: how many of 100 flushes to leave out, or `waiting` if none of them waited for the drive.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include "record.h"

#define BLOCK 4096
#define PART (1 << 16)
#define KEPT 4

struct event { struct record r; const char *data; int done; };
static struct event *events;
static size_t count, flush_count, told_count;
static struct record *flushes, *told;
#define FILES 64
static uint64_t disk_size;
// All workers count here.
static struct { atomic_int checked, wrong; } *sums;

static void need(int ok, const char *what) { if (!ok) { fprintf(stderr, "replay: %s: %s\n", what, strerror(errno)); exit(2); } }
static uint64_t next(uint64_t *x) { *x ^= *x << 13; *x ^= *x >> 7; *x ^= *x << 17; return *x; }

static int by_start(const void *a, const void *b) {
  uint64_t x = ((const struct record *)a)->began, y = ((const struct record *)b)->began;
  return x < y ? -1 : x > y;
}

static void load(const char *path, const char *forget, uint64_t seed) {
  int percent = atoi(forget), waits = strcmp(forget, "waiting") != 0;
  int fd = open(path, O_RDONLY);
  struct stat s;
  need(fd >= 0 && !fstat(fd, &s), path);
  char *all = mmap(NULL, s.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
  need(all != MAP_FAILED, path);
  size_t room = 1 << 20;
  events = malloc(room * sizeof *events);
  flushes = malloc(room * sizeof *flushes);
  told = malloc(room * sizeof *told);
  for (size_t at = 0; at + sizeof(struct record) <= (size_t)s.st_size;) {
    struct record r;
    memcpy(&r, all + at, sizeof r);
    at += sizeof r;
    need(r.magic == MAGIC, "this isn't a recording");
    if (r.kind == SIZE) { disk_size = r.at; continue; }
    if (r.kind == FLUSH) { r.at = r.at && waits; if (next(&seed) % 100 >= (uint64_t)percent && flush_count < room) flushes[flush_count++] = r; continue; }
    if (r.kind == TOLD) { need(told_count < room && r.at < FILES, "too much was told"); told[told_count++] = r; continue; }
    // The end is missing when viald stopped while it wrote.
    if (r.kind == WRITE && r.size > s.st_size - at) break;
    need(count < room, "too many writes");
    events[count++] = (struct event){r, all + at, 0};
    if (r.kind == WRITE) at += r.size;
  }
  qsort(events, count, sizeof *events, by_start);
  qsort(flushes, flush_count, sizeof *flushes, by_start);
}

static void write_at(int fd, const char *from, size_t size, off_t at) {
  for (ssize_t n; size; size -= n, from += n, at += n) { n = pwrite(fd, from, size, at); need(n > 0, "write"); }
}

static void clear(int fd, uint64_t at, uint64_t size) { need(!fallocate(fd, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE, at, size), "hole"); }

static void apply(int fd, const struct event *e, uint64_t at, uint64_t size) {
  if (e->r.kind == WRITE) write_at(fd, e->data + (at - e->r.at), size, at);
  else clear(fd, at, size);
}

// Makes `to` the same as `from`, wherever `where` has something.
static void copy_parts(int to, int from, int where) {
  static char a[PART], b[PART], nothing[PART];
  for (off_t at = 0; (at = lseek(where, at, SEEK_DATA)) >= 0;) {
    off_t end = lseek(where, at, SEEK_HOLE);
    for (size_t size; at < end; at += size) {
      size = end - at < PART ? end - at : PART;
      need(pread(from, a, size, at) == (ssize_t)size && pread(to, b, size, at) == (ssize_t)size, "read");
      if (!memcmp(a, b, size)) continue;
      if (memcmp(a, nothing, size)) write_at(to, a, size, at); else clear(to, at, size);
    }
  }
}

// What programs had been told before a cut after flush `f`, as lines with a file and its last saved entry.
static void write_told(const char *path, size_t f) {
  uint64_t until = UINT64_MAX, last[FILES] = {0};
  for (size_t i = f + 1; i < flush_count; i++) if (flushes[i].at) { until = flushes[i].ended; break; }
  for (size_t i = 0; i < told_count; i++) if (told[i].began < until && told[i].size > last[told[i].at]) last[told[i].at] = told[i].size;
  FILE *to = fopen(path, "w");
  need(to != NULL, path);
  for (int i = 0; i < FILES; i++) if (last[i]) fprintf(to, "%d %lu\n", i, (unsigned long)last[i]);
  need(!fclose(to), path);
}

static void work(int me, int workers, int cuts, uint64_t seed, const char *folder, char **script) {
  char safe_path[300], disk_path[300], told_path[300], cut_name[100];
  snprintf(safe_path, sizeof safe_path, "%s/%d.safe", folder, me);
  snprintf(disk_path, sizeof disk_path, "%s/%d.disk", folder, me);
  snprintf(told_path, sizeof told_path, "%s/%d.told", folder, me);
  int safe = open(safe_path, O_RDWR | O_CREAT | O_TRUNC, 0600), disk = open(disk_path, O_RDWR | O_CREAT | O_TRUNC, 0600);
  need(safe >= 0 && disk >= 0 && !ftruncate(safe, disk_size) && !ftruncate(disk, disk_size), folder);
  size_t first = 0;
  for (int cut = me; cut < cuts; cut += workers) {
    // Each cut comes right after one of the flushes, and they're spread over all of them.
    size_t f = (flush_count - 1) * (uint64_t)cut / (cuts > 1 ? cuts - 1 : 1);
    uint64_t saved = flushes[f].began, limit = f + 1 < flush_count ? flushes[f + 1].ended : UINT64_MAX;
    uint64_t dice = (seed + cut) * 0x9e3779b97f4a7c15 | 1;
    for (size_t i = first; i < count && events[i].r.began < saved; i++)
      if (!events[i].done && events[i].r.ended < saved) { apply(safe, &events[i], events[i].r.at, events[i].r.size); events[i].done = 1; }
    while (first < count && events[first].done) first++;
    copy_parts(disk, safe, safe);
    copy_parts(disk, safe, disk);
    // None of the rest, all of it, or some: most, half or little, in whole writes or in blocks.
    int how = cut / workers % 8, percent = (int[]){0, 100, 50, 90, 10, 50, 90, 10}[how], in_blocks = how >= 5;
    size_t rest = 0;
    for (size_t i = first; i < count && events[i].r.began < limit; i++) {
      struct event *e = &events[i];
      if (e->done) continue;
      rest++;
      uint64_t step = in_blocks ? BLOCK : e->r.size;
      for (uint64_t at = 0; at < e->r.size; at += step) {
        if (next(&dice) % 100 >= (uint64_t)percent) continue;
        apply(disk, e, e->r.at + at, e->r.size - at < step ? e->r.size - at : step);
      }
    }
    snprintf(cut_name, sizeof cut_name, "cut %d: after flush %zu of %zu, %d%% of %zu writes%s", cut, f, flush_count, percent, rest, in_blocks ? " in blocks" : "");
    char number[20], worker[20], keep[300];
    snprintf(number, sizeof number, "%d", cut);
    snprintf(worker, sizeof worker, "%d", me);
    setenv("CUT", cut_name, 1);
    setenv("NUMBER", number, 1);
    setenv("WORKER", worker, 1);
    setenv("DISK", disk_path, 1);
    write_told(told_path, f);
    setenv("TOLD", told_path, 1);
    // A few to start Vial with.
    if (getenv("KEEP") && cut % (cuts / KEPT) == cuts / KEPT / 2) {
      snprintf(keep, sizeof keep, "%s/%d.img", getenv("KEEP"), cut);
      int copy = open(keep, O_RDWR | O_CREAT | O_TRUNC, 0644);
      need(copy >= 0 && !ftruncate(copy, disk_size), keep);
      copy_parts(copy, disk, disk);
      close(copy);
    }
    fflush(stdout);
    pid_t pid = fork();
    if (!pid) {
      execvp(script[0], script);
      _exit(127);
    }
    int status;
    need(waitpid(pid, &status, 0) == pid, "wait");
    sums->checked++;
    if (status) { printf("FAILED %s\n", cut_name); sums->wrong++; }
  }
  fflush(stdout);
}

int main(int n, char **args) {
  need(n >= 8, "replay RECORDING FOLDER CUTS WORKERS SEED FORGET SCRIPT [ARG]...");
  int cuts = atoi(args[3]), workers = atoi(args[4]);
  sums = mmap(NULL, sizeof *sums, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
  need(sums != MAP_FAILED, "memory");
  uint64_t seed = strtoull(args[5], NULL, 10) * 7919 + 1;
  load(args[1], args[6], seed);
  need(flush_count > 1, "there are no flushes");
  size_t bytes = 0;
  for (size_t i = 0; i < count; i++) bytes += events[i].r.kind == WRITE ? events[i].r.size : 0;
  size_t waited = 0;
  for (size_t i = 0; i < flush_count; i++) waited += flushes[i].at;
  printf("%zu writes with %zu MB, %zu flushes, of which %zu waited for the drive, and programs heard %zu times that something is saved\n",
         count, bytes / 1000000, flush_count, waited, told_count);
  fflush(stdout);
  for (int i = 0; i < workers; i++) if (!fork()) { work(i, workers, cuts, seed, args[2], args + 7); _exit(0); }
  while (wait(NULL) > 0) {}
  printf("%d of %d cuts went wrong", sums->wrong, sums->checked);
  if (sums->checked != cuts) printf(", and %d were NOT CHECKED", cuts - sums->checked);
  printf("\n");
  return sums->wrong || sums->checked != cuts;
}
