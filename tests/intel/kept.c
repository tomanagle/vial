// Asks Linux for the translations that Vial keeps of an Intel program, as FEX does, and misuses that. It's a
// program for ARM.
//   kept open FILE           says how big they are, and tries everything to change them
//   kept want FILE COUNT     says that places in the file lacked a translation, most of them odd ones
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/fs.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

enum { TRANSLATIONS = 0x56414c54, OPEN = 1, WANT, KEEP, NEXT };

static int failed;

// Each of these has to fail.
static void refused(const char *what, long got) {
    if (got >= 0) printf("%s worked\n", what), failed = 1;
}

static void try_to_change(int fd) {
    char path[64];
    snprintf(path, sizeof path, "/proc/self/fd/%d", fd);
    refused("write", write(fd, "x", 1));
    refused("truncate", ftruncate(fd, 0));
    refused("fallocate", fallocate(fd, 0, 0, 1 << 20));
    refused("open to write", open(path, O_RDWR));
    refused("open to empty it", open(path, O_WRONLY | O_TRUNC));
    refused("truncate by name", truncate(path, 0));
    refused("chmod", fchmod(fd, 0666));
    refused("chmod by name", chmod(path, 0666));
    refused("chown", fchown(fd, 1, 1));
    refused("times", futimens(fd, 0));
    refused("attributes", fsetxattr(fd, "user.x", "y", 1, 0));
    int flags = FS_NOATIME_FL;
    refused("flags", ioctl(fd, FS_IOC_SETFLAGS, &flags));
    refused("a mapping to write to", mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) == MAP_FAILED ? -1 : 0);
    void *memory = mmap(0, 4096, PROT_READ, MAP_SHARED, fd, 0);
    refused("making a mapping writable", memory == MAP_FAILED ? 0 : mprotect(memory, 4096, PROT_READ | PROT_WRITE));
    refused("a new name", linkat(AT_FDCWD, path, AT_FDCWD, "/tmp/link", AT_SYMLINK_FOLLOW));
    refused("the folder", openat(fd, "..", O_RDONLY));
}

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    int file = open(argv[2], O_RDONLY);
    if (file < 0) return perror(argv[2]), 1;
    int root = geteuid() == 0 && getenv("PRIVILEGED");

    if (!strcmp(argv[1], "open")) {
        int fd = prctl(TRANSLATIONS, OPEN, file, 0, 0);
        if (fd < 0) return printf("%s\n", strerror(errno)), 1;
        struct stat s;
        fstat(fd, &s);
        try_to_change(fd);
        if (!root) {
            char news[536];
            refused("choosing the folder", prctl(TRANSLATIONS, KEEP, open("/tmp", O_RDONLY), 0, 0));
            refused("letting go of the folder", prctl(TRANSLATIONS, KEEP, -1, 0, 0));
            refused("reading what others want", prctl(TRANSLATIONS, NEXT, news, sizeof news, 1));
        }
        // These make no sense.
        refused("a folder", prctl(TRANSLATIONS, OPEN, open("/", O_RDONLY), 0, 0));
        refused("something in /proc", prctl(TRANSLATIONS, OPEN, open("/proc/self/maps", O_RDONLY), 0, 0));
        refused("a file that isn't open", prctl(TRANSLATIONS, OPEN, 1000, 0, 0));
        refused("something else", prctl(TRANSLATIONS, 77, 0, 0, 0));
        refused("too many", prctl(TRANSLATIONS, WANT, &s, 129, 0));
        refused("no memory", prctl(TRANSLATIONS, WANT, 8, 2, 0));
        if (!failed) printf("%s\n", s.st_size > 1000 ? "ok" : "they are empty");
        return failed;
    }

    struct stat s;
    fstat(file, &s);
    // Behind the end of the file, too
    size_t size = s.st_size + 65536;
    uint8_t *memory = mmap(0, size, PROT_READ, MAP_PRIVATE, file, 0);
    unsigned seed = 1;
    uint64_t places[128];
    for (int n = argc > 3 ? atoi(argv[3]) : 1000; n > 0; n -= 128) {
        for (int i = 0; i < 128; i++) {
            places[i] = (uintptr_t)memory + ((uint64_t)rand_r(&seed) << 16 ^ rand_r(&seed)) % size;
            if (i % 32 == 0) places[i] = i % 64 ? 0 : ~0ull; // not in any file
        }
        // Once isn't enough.
        for (int i = 0; i < 2; i++) {
            if (prctl(TRANSLATIONS, WANT, places, 128, 0)) return perror("want"), 1;
        }
    }
    puts("ok");
    return 0;
}
