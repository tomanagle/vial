// Makes one system call by number and prints its result, to see what a container may do.
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv) {
    long a[7] = {0};
    for (int i = 1; i < argc && i <= 7; i++) a[i - 1] = strtol(argv[i], 0, 0);
    long got = syscall(a[0], a[1], a[2], a[3], a[4], a[5], a[6]);
    if (got < 0) printf("errno %d\n", errno);
    else puts("ok");
}
