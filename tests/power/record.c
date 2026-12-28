// Records everything that viald does to a VM's disk, for tests/power.sh. macOS loads this into viald, where it takes
// the place of three functions. RECORD is the file to write to.
//
// A record says when something began and ended, as numbers that only grow. So what had ended before a flush began
// is what the flush has to keep in front of everything that came later.
//
// Programs in containers say what they've saved in a file called `told` in a folder of the Mac, which viald writes, too.
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <unistd.h>
#include "record.h"

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER, first = PTHREAD_MUTEX_INITIALIZER;
static atomic_ulong clock_now = 1;
static atomic_int disk = -1;
static int out = -1;

static void die(const char *what) { perror(what); abort(); }

static void put(const void *from, size_t size) {
  for (size_t done = 0; done < size;) {
    ssize_t n = write(out, (const char *)from + done, size - done);
    if (n <= 0) die("record");
    done += n;
  }
}

static void keep(uint64_t kind, uint64_t began, uint64_t ended, uint64_t at, uint64_t size, const void *data) {
  struct record r = {MAGIC, kind, began, ended, at, size};
  pthread_mutex_lock(&lock);
  put(&r, sizeof r);
  if (data) put(data, size);
  pthread_mutex_unlock(&lock);
}

// What the disk had before.
static void keep_start(const char *path) {
  int fd = open(path, O_RDONLY);
  struct stat s;
  char *part = malloc(1 << 20);
  if (fd < 0 || fstat(fd, &s) || !part) die(path);
  struct record size = {MAGIC, SIZE, 0, 0, 0, 0};
  size.at = s.st_size;
  put(&size, sizeof size);
  for (off_t at = 0; (at = lseek(fd, at, SEEK_DATA)) >= 0;) {
    off_t end = lseek(fd, at, SEEK_HOLE);
    while (at < end) {
      ssize_t n = pread(fd, part, end - at < 1 << 20 ? end - at : 1 << 20, at);
      if (n <= 0) die(path);
      keep(WRITE, 0, 0, at, n, part);
      at += n;
    }
  }
  free(part);
  close(fd);
}

static int is_disk(int fd) {
  int known = atomic_load(&disk);
  if (known >= 0) return fd == known;
  char path[PATH_MAX];
  const char *to = getenv("RECORD");
  if (!to || fcntl(fd, F_GETPATH, path) || strlen(path) < 9 || strcmp(path + strlen(path) - 9, "/data.img")) return 0;
  pthread_mutex_lock(&first);
  if (atomic_load(&disk) < 0) {
    out = open(to, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (out < 0) die(to);
    keep_start(path);
    atomic_store(&disk, fd);
  }
  pthread_mutex_unlock(&first);
  return fd == atomic_load(&disk);
}

// Each file has its place in `told`, which starts with the number of the entry that's saved.
static void hear(int fd, const struct iovec *parts, off_t at) {
  char path[PATH_MAX];
  uint64_t number;
  if (atomic_load(&disk) < 0 || at % 4096 || parts->iov_len < sizeof number) return;
  if (fcntl(fd, F_GETPATH, path) || strlen(path) < 5 || strcmp(path + strlen(path) - 5, "/told")) return;
  uint64_t now = atomic_fetch_add(&clock_now, 1);
  memcpy(&number, parts->iov_base, sizeof number);
  keep(TOLD, now, now, at / 4096, number, NULL);
}

static ssize_t record_pwritev(int fd, const struct iovec *parts, int count, off_t at) {
  if (!is_disk(fd)) {
    hear(fd, parts, at);
    return pwritev(fd, parts, count, at);
  }
  size_t size = 0, done = 0;
  for (int i = 0; i < count; i++) size += parts[i].iov_len;
  char *copy = malloc(size);
  if (!copy) die("memory");
  for (int i = 0; i < count; i++) { memcpy(copy + done, parts[i].iov_base, parts[i].iov_len); done += parts[i].iov_len; }
  uint64_t began = atomic_fetch_add(&clock_now, 1);
  // The copy, so that both have the same even if the VM changes it meanwhile.
  ssize_t n = pwrite(fd, copy, size, at);
  if (n > 0) keep(WRITE, began, atomic_fetch_add(&clock_now, 1), at, n, copy);
  free(copy);
  return n;
}

static ssize_t record_pwrite(int fd, const void *from, size_t size, off_t at) {
  struct iovec all = {(void *)from, size};
  if (is_disk(fd)) return record_pwritev(fd, &all, 1, at);
  hear(fd, &all, at);
  return pwrite(fd, from, size, at);
}

// Notes which files and folders of the Mac were saved for good, in a list next to the recording.
static void note(int fd) {
  char path[PATH_MAX + 1], list[PATH_MAX];
  const char *to = getenv("RECORD");
  if (!to || fcntl(fd, F_GETPATH, path) || snprintf(list, sizeof list, "%s.saved", to) >= (int)sizeof list) return;
  int l = open(list, O_WRONLY | O_CREAT | O_APPEND, 0644);
  if (l < 0) die(list);
  strcat(path, "\n");
  if (write(l, path, strlen(path)) < 0) die(list);
  close(l);
}

static int record_fcntl(int fd, int what, ...) {
  va_list more;
  va_start(more, what);
  void *with = va_arg(more, void *);
  va_end(more);
  if ((what != F_BARRIERFSYNC && what != F_FULLFSYNC && what != F_PUNCHHOLE) || !is_disk(fd)) {
    int got = fcntl(fd, what, with);
    if (what == F_FULLFSYNC && !got) note(fd);
    return got;
  }
  uint64_t began = atomic_fetch_add(&clock_now, 1);
  int got = fcntl(fd, what, with);
  if (got < 0) return got;
  uint64_t ended = atomic_fetch_add(&clock_now, 1);
  if (what == F_PUNCHHOLE) { const fpunchhole_t *hole = with; keep(HOLE, began, ended, hole->fp_offset, hole->fp_length, NULL); }
  else keep(FLUSH, began, ended, what == F_FULLFSYNC, 0, NULL);
  return got;
}

#define INSTEAD(ours, theirs) \
  __attribute__((used, section("__DATA,__interpose"))) static const struct { const void *new, *old; } instead_##theirs = {ours, theirs}
INSTEAD(record_pwrite, pwrite);
INSTEAD(record_pwritev, pwritev);
INSTEAD(record_fcntl, fcntl);
