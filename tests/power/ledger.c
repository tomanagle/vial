// Writes files in ways that only work out if the disk keeps its promises, and checks afterwards whether they did.
//
//   ledger write FOLDER SECONDS TOLD   Several threads write, and each only goes on once Linux says that something is saved.
//                                      It also says so in the file TOLD, outside of the disk that we test.
//   ledger check FOLDER                After a power cut. Whatever came after something else proves that it was saved, and
//                                      so does the list in $TOLD, if there's one.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MAGIC 0x4c6564676572
#define MOST (2 << 20)
struct entry { uint64_t magic, number, size, sum; };

static const char *folder;
static double until;
static int told = -1;

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static void need(int ok, const char *what) { if (!ok) { fprintf(stderr, "%s: %s\n", what, strerror(errno)); exit(2); } }
static uint64_t mix(uint64_t x) { x ^= x >> 31; x *= 0x7fb5d329728ea185; x ^= x >> 27; x *= 0x81dadef4bc2dd44d; return x ^ x >> 33; }

// Entry `number` of a file is always the same: a header, and then bytes that follow from the number.
static size_t make(char *to, uint64_t who, uint64_t number, size_t size) {
  struct entry e = {MAGIC, number, size, mix(who * 1000003 + number)};
  memcpy(to, &e, sizeof e);
  uint64_t x = e.sum;
  for (size_t i = sizeof e; i < size; i += 8) { x = mix(x + i); memcpy(to + i, &x, size - i < 8 ? size - i : 8); }
  return size;
}

static size_t size_of(uint64_t who, uint64_t number, size_t most) { return sizeof(struct entry) + mix(who * 77 + number) % (most - sizeof(struct entry)); }

// Tells the world that entry `number` is saved. At once, so without Linux keeping it for a while.
static void tell(uint64_t who, uint64_t number) {
  static __thread uint64_t *page;
  if (!page) need(!posix_memalign((void **)&page, 4096, 4096), "memory");
  memset(page, 0, 4096);
  *page = number;
  need(pwrite(told, page, 4096, who * 4096) == 4096, "tell");
}

static void write_all(int fd, const char *from, size_t size) { for (ssize_t n; size; from += n, size -= n) { n = write(fd, from, size); need(n > 0, "write"); } }

static int open_at(int flags, const char *format, uint64_t a, uint64_t b) {
  char name[300], path[600];
  snprintf(name, sizeof name, format, (unsigned long)a, (unsigned long)b);
  snprintf(path, sizeof path, "%s/%s", folder, name);
  return open(path, flags, 0644);
}

static void save_folder(void) { int fd = open(folder, O_RDONLY | O_DIRECTORY); need(fd >= 0 && !fsync(fd), "save the folder"); close(fd); }

// Adds an entry to one file, saves it, then the same to another file. So the second never knows more than the first.
static void *chain(void *arg) {
  uint64_t who = (uintptr_t)arg;
  char *text = malloc(MOST);
  int a = open_at(O_CREAT | O_WRONLY | O_APPEND, "chain.%lu.%lu", who, 0), b = open_at(O_CREAT | O_WRONLY | O_APPEND, "chain.%lu.%lu", who, 1);
  need(a >= 0 && b >= 0, "chain");
  save_folder();
  for (uint64_t n = 1; now() < until; n++) {
    size_t size = make(text, who, n, size_of(who, n, who % 2 ? 600 : 20000));
    write_all(a, text, size);
    need(!fdatasync(a), "fdatasync");
    write_all(b, text, size);
    need(!fsync(b), "fsync");
    tell(who, n);
  }
  return NULL;
}

// Replaces a file by a new one, like editors and databases do, and then notes which one is there.
static void *swap(void *arg) {
  uint64_t who = (uintptr_t)arg;
  char *text = malloc(MOST), from[600], to[600];
  snprintf(from, sizeof from, "%s/swap.%lu.new", folder, (unsigned long)who);
  snprintf(to, sizeof to, "%s/swap.%lu", folder, (unsigned long)who);
  int notes = open_at(O_CREAT | O_WRONLY | O_APPEND, "swap.%lu.notes", who, 0);
  need(notes >= 0, "notes");
  for (uint64_t n = 1; now() < until; n++) {
    int fd = open(from, O_CREAT | O_WRONLY | O_TRUNC, 0644);
    need(fd >= 0, from);
    write_all(fd, text, make(text, who, n, size_of(who, n, 300000)));
    need(!fsync(fd), "fsync");
    close(fd);
    need(!rename(from, to), "rename");
    save_folder();
    write_all(notes, text, make(text, who, n, 64));
    need(!fdatasync(notes), "fdatasync");
    tell(who, n);
  }
  return NULL;
}

// Makes files and deletes old ones, so that their space is given back and used again. Files that are noted have to be
// there, unless it's noted that they go.
static void *keep(void *arg) {
  uint64_t who = (uintptr_t)arg;
  char *text = malloc(MOST), path[600];
  int notes = open_at(O_CREAT | O_WRONLY | O_APPEND, "keep.%lu.notes", who, 0), gone = open_at(O_CREAT | O_WRONLY | O_APPEND, "keep.%lu.gone", who, 0);
  need(notes >= 0 && gone >= 0, "notes");
  save_folder();
  for (uint64_t n = 1; now() < until; n++) {
    int fd = open_at(O_CREAT | O_WRONLY | O_EXCL, "keep.%lu.%lu", who, n);
    need(fd >= 0, "keep");
    write_all(fd, text, make(text, who, n, size_of(who, n, MOST)));
    need(!fsync(fd), "fsync");
    close(fd);
    save_folder();
    write_all(notes, text, make(text, who, n, 64));
    need(!fdatasync(notes), "fdatasync");
    tell(who, n);
    if (n <= 8) continue;
    write_all(gone, text, make(text, who, n - 8, 64));
    need(!fdatasync(gone), "fdatasync");
    snprintf(path, sizeof path, "%s/keep.%lu.%lu", folder, (unsigned long)who, (unsigned long)n - 8);
    need(!unlink(path), "unlink");
  }
  return NULL;
}

static int wrong;
static void say(const char *what, uint64_t who, uint64_t a, uint64_t b) { printf("WRONG: %s in %lu: %lu, %lu\n", what, (unsigned long)who, (unsigned long)a, (unsigned long)b); wrong = 1; }

static char *read_file(int fd, size_t *size) {
  struct stat s;
  need(!fstat(fd, &s), "stat");
  char *text = malloc(s.st_size + 1);
  *size = 0;
  for (ssize_t n; *size < (size_t)s.st_size && (n = read(fd, text + *size, s.st_size - *size)) != 0; *size += n) need(n > 0, "read");
  close(fd);
  return text;
}

// How many entries a file has, and how many bytes of something else come after them.
static uint64_t count(const char *text, size_t size, uint64_t who, size_t *rest) {
  static char want[MOST];
  uint64_t n = 0;
  for (size_t at = 0;;) {
    struct entry e;
    *rest = size - at;
    if (size - at < sizeof e) return n;
    memcpy(&e, text + at, sizeof e);
    if (e.magic != MAGIC || e.number != n + 1 || e.size < sizeof e || e.size > MOST || e.size > size - at) return n;
    make(want, who, n + 1, e.size);
    if (memcmp(want, text + at, e.size)) return n;
    at += e.size;
    n++;
  }
}

// The entries of a file that only one writes to. The last one may be cut short, but nothing may be missing before that.
static uint64_t entries(const char *format, uint64_t a, uint64_t b, uint64_t who, size_t most) {
  int fd = open_at(O_RDONLY, format, a, b);
  if (fd < 0) return 0;
  size_t size, rest;
  char *text = read_file(fd, &size);
  uint64_t n = count(text, size, who, &rest);
  if (rest > most) say("entries are missing or broken after", who, n, rest);
  free(text);
  return n;
}

static int is_whole(int fd, uint64_t who, uint64_t *number) {
  size_t size;
  char *text = read_file(fd, &size), *want = malloc(MOST);
  struct entry e = {0};
  if (size >= sizeof e) memcpy(&e, text, sizeof e);
  *number = e.number;
  int ok = e.magic == MAGIC && e.size == size && size <= MOST;
  if (ok) { make(want, who, e.number, size); ok = !memcmp(want, text, size); }
  free(text);
  free(want);
  return ok;
}

// What programs were told is saved has to be there.
static void compare(const uint64_t *heard, uint64_t who, uint64_t there) { if (there < heard[who]) say("a program heard that it's saved, and it's gone", who, heard[who], there); }

static void check(void) {
  uint64_t all = 0, a, b, n, heard[64] = {0};
  FILE *list = getenv("TOLD") ? fopen(getenv("TOLD"), "r") : NULL;
  while (list && fscanf(list, "%lu %lu", &a, &b) == 2) if (a < 64) heard[a] = b;
  if (list) fclose(list);
  for (uint64_t who = 0; who < 4; who++) {
    size_t most = who % 2 ? 600 : 20000;
    a = entries("chain.%lu.%lu", who, 0, who, most);
    b = entries("chain.%lu.%lu", who, 1, who, most);
    if (b > a || a > b + 1) say("one was saved before the other", who, a, b);
    compare(heard, who, b);
    all += a;
  }
  for (uint64_t who = 10; who < 12; who++) {
    int fd = open_at(O_RDONLY, "swap.%lu", who, 0);
    a = entries("swap.%lu.notes", who, 0, who, 64);
    b = 0;
    if (fd >= 0 && !is_whole(fd, who, &b)) say("a replaced file is broken", who, a, b);
    if (b < a || b > a + 1) say("another file than noted is there", who, a, b);
    compare(heard, who, a);
    all += a;
  }
  for (uint64_t who = 20; who < 23; who++) {
    a = entries("keep.%lu.notes", who, 0, who, 64);
    b = entries("keep.%lu.gone", who, 0, who, 64);
    if (b > a) say("deleted before it was noted", who, a, b);
    compare(heard, who, a);
    for (uint64_t i = 1; i <= a; i++) {
      int fd = open_at(O_RDONLY, "keep.%lu.%lu", who, i);
      if (fd < 0) { if (i > b) say("a saved file is gone", who, i, a); continue; }
      if (i + 1 <= b) say("a deleted file is back", who, i, b);
      if (!is_whole(fd, who, &n) || n != i) say("a saved file is broken", who, i, n);
    }
    all += a;
  }
  printf("%lu entries\n", (unsigned long)all);
}

int main(int count, char **args) {
  need(count >= 3, "ledger write FOLDER SECONDS TOLD | check FOLDER");
  folder = args[2];
  if (!strcmp(args[1], "check")) { check(); return wrong; }
  need(count >= 5, "write needs SECONDS and TOLD");
  told = open(args[4], O_CREAT | O_WRONLY | O_DIRECT, 0644);
  need(told >= 0, args[4]);
  until = now() + atof(args[3]);
  pthread_t all[9];
  int n = 0;
  for (uintptr_t who = 0; who < 4; who++) pthread_create(&all[n++], NULL, chain, (void *)who);
  for (uintptr_t who = 10; who < 12; who++) pthread_create(&all[n++], NULL, swap, (void *)who);
  for (uintptr_t who = 20; who < 23; who++) pthread_create(&all[n++], NULL, keep, (void *)who);
  while (n) pthread_join(all[--n], NULL);
  return 0;
}
