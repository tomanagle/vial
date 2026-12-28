// What record.c writes and replay.c reads: a `struct record`, and for a WRITE, `size` bytes after it. A FLUSH has 1 as `at`
// if it waited until the drive had everything for good. For TOLD, a program said that it had saved entry `size` of file `at`.
#define MAGIC 0x5669616c44697363
enum { SIZE, WRITE, HOLE, FLUSH, TOLD };
struct record { uint64_t magic, kind, began, ended, at, size; };
