// Programs that share a file, in a container and on the Mac. Linux keeps content of the Mac's files in its
// memory, and has to notice when that's old. This works on both sides.
//
//   both turns FILE mac|linux SECONDS     each writes a number, and the other one has to see it before it goes on.
//                                         The one on Linux reads it in all the ways there are, and nearly always
//                                         writes elsewhere in the file first. Another program there does that too,
//                                         now and then
//   both lines FILE NAME SECONDS LONGEST  adds lines to the end, up to 300 MB of them, and says
//                                         how many. On Linux, their memory goes away and comes back meanwhile
//   both check FILE [NAME COUNT]...       looks for lines that are missing or broken
//   both ways FILE SECONDS                changes a file in all the ways there are, and reads it after each one. At
//                                         the end FILE.expected has what should be in it. For Linux
#define _GNU_SOURCE
#include "pattern.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <time.h>
#include <unistd.h>

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void need(int ok, const char *what) {
    if (ok) return;
    printf("FAILED to %s: %s\n", what, strerror(errno));
    exit(1);
}

// The numbers of both are far enough apart to be in different pages, wherever those are 16 KB.
enum { MAC = 100, LINUX = 40000, ELSEWHERE = 100000, ANOTHER = 150000, SIZE = 200000 };

static uint64_t number_at(int fd, long at) {
    uint64_t n = 0;
    need(pread(fd, &n, sizeof n, at) == sizeof n, "read");
    return n;
}

// Writes to its own part of the file for a moment, stops for a moment, and always finds what it wrote.
static int another(const char *path, double seconds) {
    int fd = open(path, O_RDWR);
    need(fd >= 0, "open");
    double end = now() + seconds;
    for (uint64_t n = 1; now() < end; n++) {
        long at = ANOTHER + n % 5000 * 8;
        need(pwrite(fd, &n, sizeof n, at) == sizeof n, "write");
        if (n > 5000 && number_at(fd, at + 8 - (n % 5000 == 4999) * 40000) != n - 4999) {
            printf("WRONG: another program's number %lu is gone\n", (long)n - 4999);
            return 1;
        }
        if (number_at(fd, at) != n) {
            printf("WRONG: another program's number %lu isn't there\n", (long)n);
            return 1;
        }
        if (n % 500 == 0) usleep(1000);
    }
    return 0;
}

static int turns(const char *path, int mac, double seconds) {
    double end = now() + seconds, slowest = 0;
    int fd = open(path, O_RDWR | O_CREAT, 0644);
    need(fd >= 0, "open");
    if (mac) need(!ftruncate(fd, 0) && !ftruncate(fd, SIZE), "make the file longer");
    struct stat s;
    do need(!fstat(fd, &s), "look"); while (s.st_size != SIZE);
    pid_t child = 0;
    if (!mac) {
        fflush(stdout);
        child = fork();
        need(child >= 0, "start another program");
        if (!child) exit(another(path, seconds));
    }
    volatile uint64_t *map = mmap(NULL, SIZE, PROT_READ, MAP_SHARED, fd, 0);
    need(map != MAP_FAILED, "map");
    uint64_t n = 1, last = 0;
    for (; !last; n++) {
        if (mac) {
            // Nobody has to close the file, or change its size, for the other side to notice.
            last = now() > end ? 1UL << 63 : 0;
            uint64_t next = n | last;
            need(pwrite(fd, &next, sizeof next, MAC) == sizeof next, "write");
        }
        double since = now();
        for (int tries = 0;; tries++) {
            uint64_t got, scribble = n * 1000 + tries;
            if (!mac && n % 8) need(pwrite(fd, &scribble, sizeof scribble, ELSEWHERE + n % 1000 * 8) == sizeof scribble, "write elsewhere");
            if (mac) got = number_at(fd, LINUX);
            else if (n % 4 == 0 || n % 8 == 1) {
                int again = open(path, O_RDONLY);
                need(again >= 0, "open again");
                got = number_at(again, MAC);
                close(again);
            } else if (n % 4 == 1) got = number_at(fd, MAC);
            else {
                need(!fstat(fd, &s), "look");
                got = n % 4 == 2 ? number_at(fd, MAC) : 0;
                if (n % 4 == 3) memcpy(&got, (const char *)map + MAC, sizeof got);
            }
            if (!mac) last = got & 1UL << 63;
            if ((got & ~(1UL << 63)) == n) break;
            if ((got & ~(1UL << 63)) != n - 1 || now() - since > 20) {
                long at = mac ? LINUX : MAC;
                uint64_t mapped, later;
                memcpy(&mapped, (const char *)map + at, sizeof mapped);
                later = number_at(fd, at);
                printf("WRONG: %s saw %lu instead of %lu, after %.1f s and %d tries, then %lu in the map and %lu in the file\n", mac ? "the Mac" : "Linux",
                       (long)got, (long)n, now() - since, tries, (long)mapped, (long)later);
                return 1;
            }
        }
        if (now() - since > slowest) slowest = now() - since;
        if (!mac) need(pwrite(fd, &n, sizeof n, LINUX) == sizeof n, "answer");
    }
    int status = 0;
    if (child) need(waitpid(child, &status, 0) == child, "wait for the other program");
    printf("%lu turns, of which the slowest took %.0f ms\n", (long)n - 1, slowest * 1000);
    return n < 10 || status;
}

enum { LINE = 1 << 20 };

#ifdef __linux__
// Linux takes memory away from a program for a moment when it moves that, and brings it back when the program or
// a write needs it. Here that happens all the time.
static void *take_away(void *line) {
    while (!madvise(line, LINE, MADV_DONTNEED)) usleep(10);
    return NULL;
}
#endif

static int lines(const char *path, const char *name, double seconds, int longest) {
    static char kept[LINE], *line = kept;
#ifdef __linux__
    pthread_t thread;
    line = mmap(NULL, LINE, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    need(line != MAP_FAILED, "get memory");
    need(!pthread_create(&thread, NULL, take_away, line), "start a thread");
#endif
    int fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0644), n = 0;
    need(fd >= 0, "open");
    long room = 300000000;
    for (double end = now() + seconds; now() < end && room > 0; n++) {
        int len = mix(n) % longest, at = snprintf(line, LINE, "%c %d %d ", *name, n, len);
        memset(line + at, *name, len);
        line[at + len] = '\n';
        need(write(fd, line, at + len + 1) == at + len + 1, "write a line");
        room -= at + len + 1;
    }
    printf("%c %d\n", *name, n);
    return 0;
}

static int check(const char *path, char **names, int count) {
    static char line[1 << 20];
    int next[256] = {0}, broken = 0, missing = 0, all = 0, told = 0;
    FILE *f = fopen(path, "r");
    need(!!f, "open");
    while (fgets(line, sizeof line, f)) {
        unsigned char name;
        int n, len, at = 0, size = strlen(line);
        int ok = sscanf(line, "%c %d %d%n", &name, &n, &len, &at) == 3 && size == at + 1 + len + 1 && line[size - 1] == '\n';
        for (int i = at + 1; ok && i < size - 1; i++) ok = line[i] == name;
        if (!ok) broken++;
        else {
            // Each one's own lines are in order.
            if (n != next[name]) {
                missing += n > next[name] ? n - next[name] : 1;
                if (told++ < 5) printf("MISSING: %c went from line %d to %d\n", name, next[name] - 1, n);
            }
            next[name] = n + 1;
            all++;
        }
    }
    for (int i = 0; i + 1 < count; i += 2) {
        int expected = atoi(names[i + 1]), got = next[(unsigned char)*names[i]];
        if (got < expected) missing += expected - got;
        if (!expected) missing++;
    }
    printf("%d broken lines and %d missing ones, of %d\n", broken, missing, all);
    return broken || missing;
}

#ifdef __linux__
enum { MOST = 400000 };

// Before each write, Linux wants to know whether the file has special rights that end with it.
static void rights(int fd) {
    char value[10];
    struct stat s;
    need(fgetxattr(fd, "security.capability", value, sizeof value) < 0 && errno == ENODATA, "have no special rights");
    need(!fsetxattr(fd, "user.color", "red", 3, 0) && fgetxattr(fd, "user.color", value, sizeof value) == 3, "attach something");
    need(!memcmp(value, "red", 3) && !fremovexattr(fd, "user.color"), "find it again");
    need(fgetxattr(fd, "user.color", value, sizeof value) < 0 && errno == ENODATA, "remove it");
    if (getuid()) {
        need(!fchmod(fd, 06777) && !fstat(fd, &s) && (s.st_mode & 07777) == 06777, "give it special rights");
        need(write(fd, "x", 1) == 1 && !fstat(fd, &s) && (s.st_mode & 07777) == 0777 && !ftruncate(fd, 0), "end them");
    }
}

// When a program's memory ends in the middle of what it adds, the file gets what was there. `fd` adds to an empty file.
static void half(int fd) {
    char back[3 * 4096], *memory = mmap(NULL, 3 * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    need(memory != MAP_FAILED && !munmap(memory + 2 * 4096, 4096), "get memory");
    memset(memory, 'x', 100);
    memset(memory + 100, 'y', 2 * 4096 - 100);
    need(write(fd, memory + 2 * 4096, 10) < 0 && errno == EFAULT, "refuse memory that isn't there");
    need(write(fd, memory + 99, 3 * 4096 - 99) == 2 * 4096 - 99, "add what was there");
    need(pread(fd, back, sizeof back, 0) == 2 * 4096 - 99 && !memcmp(back, memory + 99, 2 * 4096 - 99) && !ftruncate(fd, 0), "find that in the file");
    munmap(memory, 2 * 4096);
}

static int ways(const char *path, double seconds) {
    static char expected[MOST * 2], data[MOST * 2], piece[MOST];
    long size = 0, changes = 0;
    uint64_t seed = time(NULL), step = 0;
    const char *last = "nothing";
    int plain = open(path, O_RDWR | O_CREAT | O_TRUNC, 0644), adds = open(path, O_RDWR | O_APPEND), past = open(path, O_RDWR | O_DIRECT);
    need(plain >= 0 && adds >= 0 && past >= 0, "open");
    char *map = mmap(NULL, MOST, PROT_READ | PROT_WRITE, MAP_SHARED, plain, 0);
    need(map != MAP_FAILED, "map");
    rights(plain);
    half(adds);
#define any(n) (mix(seed + step++) % (n))
    for (double end = now() + seconds; now() < end; changes++) {
        long at = any(MOST - 1), len = any(4) ? any(300) : any(60000);
        for (long n = 0; n < len; n += 8) {
            uint64_t word = mix(seed + step++);
            memcpy(piece + n, &word, 8);
        }
        if (at + len > MOST) len = MOST - at;
        if (!any(2) && at > size) at = size ? any(size) : 0;
        struct iovec two[2] = {{piece, len / 3}, {piece + len / 3, len - len / 3}};
        long got = len;
        int how = any(11);
        // Files that got too long start again.
        if (size + len > MOST && (how == 3 || how == 4)) how = 6;
        switch (how) {
        case 0: last = "pwrite"; got = pwrite(plain, piece, len, at); break;
        case 1: last = "pwritev"; got = pwritev(plain, two, 2, at); break;
        case 2: last = "pwrite past the cache"; got = pwrite(past, piece, len, at); break;
        case 3: last = "append"; got = write(adds, piece, len); at = size; break;
        case 4: last = "pwritev2 with RWF_APPEND"; got = pwritev2(plain, two, 2, 0, RWF_APPEND); at = size; break;
        case 5: last = "pwritev2 with RWF_NOAPPEND"; got = pwritev2(adds, two, 2, at, 0x20); break;
        case 6:
            last = "ftruncate";
            at = any(2) ? at : at / 8;
            got = ftruncate(plain, at);
            if (at < size) memset(expected + at, 0, size - at);
            size = at;
            len = 0;
            break;
        case 7:
            last = "fallocate to make a hole";
            got = fallocate(plain, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE, at, len + 1);
            if (got && errno == EOPNOTSUPP) got = 0, len = 0;
            else if (at < size) memset(expected + at, 0, len + 1 > size - at ? size - at : len + 1);
            len = 0;
            break;
        case 8:
        case 9:
            last = how == 8 ? "a map" : "a map, and msync";
            // There's nothing behind the end.
            if (at + len > size) len = at < size ? size - at : 0;
            memcpy(map + at, piece, len);
            got = how == 9 && msync(map, MOST, MS_SYNC) ? -1 : len;
            break;
        case 10: last = "opening it again"; close(plain); plain = open(path, O_RDWR); len = 0; got = plain < 0 ? -1 : 0; break;
        }
        if (got != len) {
            printf("FAILED: %s of %ld bytes at %ld gave %ld: %s (seed %lu)\n", last, len, at, got, strerror(errno), (long)seed);
            return 1;
        }
        if (len) memcpy(expected + at, piece, len);
        if (len && at + len > size) size = at + len;

        struct stat s;
        if (!any(3)) {
            need(!fstat(any(2) ? plain : adds, &s), "look");
            if (s.st_size != size) {
                printf("WRONG: %ld bytes instead of %ld after %s, change %ld (seed %lu)\n", (long)s.st_size, size, last, changes, (long)seed);
                return 1;
            }
        }
        long from = any(2) ? at : any(MOST), room = any(4) ? 1 + any(5000) : MOST, more = from < size ? size - from : 0;
        if (more > room) more = room;
        int kind = any(4);
        if (kind < 3) got = pread(kind == 0 ? plain : kind == 1 ? adds : past, data, room, from);
        else memcpy(data, map + from, got = more);
        for (long n = 0; got == more && n < more; n++) {
            if (data[n] == expected[from + n]) continue;
            printf("WRONG: byte %ld of %ld, after %s at %ld, change %ld, read %s (seed %lu)\n", from + n, size, last, at, changes,
                   kind == 2 ? "past the cache" : kind == 3 ? "in the map" : "from the cache", (long)seed);
            return 1;
        }
        if (got != more) {
            printf("WRONG: read %ld bytes at %ld of %ld instead of %ld, after %s (seed %lu)\n", got, from, size, more, last, (long)seed);
            return 1;
        }
    }
    snprintf(data, sizeof data, "%s.expected", path);
    int to = open(data, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    need(to >= 0 && write(to, expected, size) == size, "write what should be there");
    printf("%ld changes\n", changes);
    return 0;
}
#endif

int main(int count, char **args) {
    if (count == 5 && !strcmp(args[1], "turns")) return turns(args[2], !strcmp(args[3], "mac"), atof(args[4]));
    if (count == 6 && !strcmp(args[1], "lines")) return lines(args[2], args[3], atof(args[4]), atoi(args[5]));
    if (count >= 3 && !strcmp(args[1], "check")) return check(args[2], args + 3, count - 3);
#ifdef __linux__
    if (count == 4 && !strcmp(args[1], "ways")) return ways(args[2], atof(args[3]));
#endif
    return 2;
}
