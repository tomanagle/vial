# Makes a text to pack and a program to compile. They are the same every time.
import random

random.seed(1)
words = ["the ", "quick ", "brown ", "fox ", None]
with open("/b/text", "w") as out:
    out.write("".join(random.choice(words) or f"{random.randrange(999)} " for _ in range(2400000)))
random.seed(2)
with open("/b/big.c", "w") as out:
    for i in range(1500):
        a, b, c = random.randrange(2, 99), random.randrange(99), random.randrange(9)
        out.write(f"int f{i}(int *a, int n) {{ int s = {i}; for (int i = 0; i < n; i++) {{ if (a[i] % {a} == 0) s += a[i] * {b}; else s ^= a[(i * {c}) % n]; }} return s; }}\n")
