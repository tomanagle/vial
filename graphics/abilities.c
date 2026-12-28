// Writes what Mesa asks a card about: which version of Venus, with which extensions, the server speaks. That's the same
// on every Mac, so nobody has to start the server to know it.
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

size_t vkr_get_capset(void *to, uint32_t flags);

int main(int count, char **words) {
    char abilities[4096] = { 0 };
    if (count != 2) return 64;
    size_t size = vkr_get_capset(abilities, 0);
    FILE *file = fopen(words[1], "wb");
    return !(file && size > 0 && size <= sizeof(abilities) && fwrite(abilities, 1, size, file) == size && fclose(file) == 0);
}
