// Times what programs do with files. Usage: files STEP FOLDER, for one of the steps below. Each prints
// lines with a name, a number and a unit.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

enum { FOLDERS = 100, FILES = 100, BIG = 1 << 30, PIECE = 1 << 20 };
static char buffer[PIECE];

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}
static void need(int ok, const char *what) {
  if (!ok) { fprintf(stderr, "%s: %s\n", what, strerror(errno)); exit(1); }
}
static void each(const char *what, double from, int count) { printf("%s\t%.1f\tus\n", what, (now() - from) / count * 1e6); }
static void speed(const char *what, double from) { printf("%s\t%.2f\tGB/s\n", what, BIG / 1e9 / (now() - from)); }

static void name(char *to, const char *root, int n) { sprintf(to, "%s/d%02d/file-%02d.js", root, n / FILES, n % FILES); }

static int walk(const char *root) {
  int count = 0;
  char path[4096];
  DIR *d = opendir(root);
  need(d != NULL, root);
  for (struct dirent *e; (e = readdir(d));) {
    if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
    struct stat s;
    sprintf(path, "%s/%s", root, e->d_name);
    need(!lstat(path, &s), path);
    count++;
    if (S_ISDIR(s.st_mode)) count += walk(path);
  }
  closedir(d);
  return count;
}
static void read_all(const char *root) {
  char path[4096];
  for (int n = 0; n < FOLDERS * FILES; n++) {
    name(path, root, n);
    int fd = open(path, O_RDONLY);
    need(fd >= 0, path);
    while (read(fd, buffer, 65536) > 0) {}
    close(fd);
  }
}
static void read_big(const char *path, const char *what) {
  int fd = open(path, O_RDONLY);
  need(fd >= 0, path);
  double t = now();
  while (read(fd, buffer, PIECE) > 0) {}
  speed(what, t);
  close(fd);
}

// A tree and a big file that the Mac made just before, so Linux has never seen them.
static void visit(const char *root) {
  char path[4096], tree[4096];
  sprintf(tree, "%s/tree", root);
  double t = now();
  int count = walk(tree);
  each("list and stat, first time", t, count);
  t = now();
  walk(tree);
  each("list and stat, again", t, count);
  t = now();
  read_all(tree);
  each("open, read 4 KB, close, first time", t, FOLDERS * FILES);
  t = now();
  read_all(tree);
  each("open, read 4 KB, close, again", t, FOLDERS * FILES);
  t = now();
  for (int n = 0; n < FOLDERS * FILES; n++) {
    struct stat s;
    sprintf(path, "%s/d%02d/missing-%02d.js", tree, n / FILES, n % FILES);
    need(stat(path, &s) < 0, "a file that shouldn't be there");
  }
  each("look for a file that isn't there", t, FOLDERS * FILES);
  sprintf(path, "%s/big", root);
  read_big(path, "read 1 GB, first time");
  read_big(path, "read 1 GB, again");
  int fd = open(path, O_RDONLY);
  unsigned long at = 12345;
  t = now();
  for (int n = 0; n < 20000; n++) {
    at = at * 6364136223846793005UL + 1442695040888963407UL;
    need(pread(fd, buffer, 4096, (at >> 20) % (BIG / 4096) * 4096) == 4096, path);
  }
  each("read 4 KB somewhere in 1 GB", t, 20000);
  close(fd);
}

static void change(const char *root) {
  char path[4096], tree[4096], other[4096];
  sprintf(tree, "%s/new", root);
  need(!mkdir(tree, 0755), tree);
  for (int n = 0; n < FOLDERS; n++) { sprintf(path, "%s/d%02d", tree, n); need(!mkdir(path, 0755), path); }
  double t = now();
  for (int n = 0; n < FOLDERS * FILES; n++) {
    name(path, tree, n);
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0644);
    need(fd >= 0 && write(fd, buffer, 4096) == 4096, path);
    close(fd);
  }
  each("create, write 4 KB, close", t, FOLDERS * FILES);
  t = now();
  for (int n = 0; n < FOLDERS * FILES; n++) {
    name(path, tree, n);
    strcpy(other, path);
    strcat(other, "x");
    need(!rename(path, other), path);
  }
  each("rename", t, FOLDERS * FILES);
  t = now();
  for (int n = 0; n < FOLDERS * FILES; n++) { name(path, tree, n); strcat(path, "x"); need(!unlink(path), path); }
  each("delete", t, FOLDERS * FILES);

  sprintf(path, "%s/small", tree);
  int fd = open(path, O_RDWR | O_CREAT, 0644);
  t = now();
  for (int n = 0; n < 20000; n++) need(write(fd, buffer, 100) == 100, path);
  each("append 100 bytes", t, 20000);
  t = now();
  for (int n = 0; n < 1000; n++) need(pwrite(fd, buffer, 4096, n % 100 * 4096) == 4096 && !fsync(fd), path);
  each("write 4 KB and fsync", t, 1000);
  close(fd);
  sprintf(path, "%s/big", tree);
  fd = open(path, O_RDWR | O_CREAT, 0644);
  t = now();
  for (int n = 0; n < BIG / PIECE; n++) need(write(fd, buffer, PIECE) == PIECE, path);
  speed("write 1 GB", t);
  need(!fsync(fd), path);
  t = now();
  volatile unsigned sum = 0;
  char *m = mmap(NULL, BIG, PROT_READ, MAP_SHARED, fd, 0);
  if (m == MAP_FAILED) puts("map 1 GB\t0\tGB/s");
  else { for (long n = 0; n < BIG; n += 4096) sum += m[n]; speed("map 1 GB and look at each page", t); }
  close(fd);
  return (void)sum;
}

int main(int argc, char **argv) {
  need(argc == 3, "files visit|change FOLDER");
  memset(buffer, 'x', sizeof buffer);
  if (!strcmp(argv[1], "visit")) visit(argv[2]); else change(argv[2]);
}
