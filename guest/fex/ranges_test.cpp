// Checks what patch 12 does to FEX's lists of used pages, against the same thing done one page at a time.
// The build of FEX runs it. Pages around the list aren't mapped, so reading past it ends the test.
#include "Utils/Allocator/FlexBitSet.h"

#include <cstdio>
#include <cstdlib>
#include <random>
#include <sys/mman.h>
#include <vector>

static std::mt19937_64 Random {20261226};
static size_t Below(size_t Limit) {
  return Random() % Limit;
}

static void Expect(bool Right, const char* What, size_t Got, size_t Wanted) {
  if (!Right) {
    printf("%s: got %zu, wanted %zu\n", What, Got, Wanted);
    exit(1);
  }
}

template<typename Word>
static void Check(size_t Rounds) {
  // The list ends where the page ends.
  auto Pages = static_cast<char*>(mmap(nullptr, 3 * 4096, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0));
  mprotect(Pages + 4096, 4096, PROT_READ | PROT_WRITE);

  for (size_t Round = 0; Round < Rounds; ++Round) {
    const size_t Size = (1 + Below(12)) * sizeof(Word) * 8;
    auto Set = reinterpret_cast<FEXCore::FlexBitSet<Word>*>(Pages + 2 * 4096 - Size / 8);
    std::vector<bool> Used(Size);
    Set->MemClear(Size);

    for (size_t Step = 0; Step < 40; ++Step) {
      const size_t Begin = Below(Size), Count = Below(Below(4) ? std::min<size_t>(Size - Begin, 9) + 1 : Size - Begin + 1);
      const bool Use = Below(2);
      size_t Changed {};
      for (size_t i = Begin; i < Begin + Count; ++i) {
        Changed += Used[i] != Use;
        Used[i] = Use;
      }
      const size_t Got = Use ? Set->SetRange(Begin, Count) : Set->ClearRange(Begin, Count);
      Expect(Got == Changed, "changed pages", Got, Changed);
      for (size_t i = 0; i < Size; ++i) {
        Expect(Set->Get(i) == Used[i], "page", i, Used[i]);
      }

      // A free range of `Length` pages: the first from `From` on, and the last that ends at `From` and doesn't begin before `Lowest`.
      const size_t From = Below(Size), Length = 1 + Below(Below(3) ? 12 : Size), Lowest = Below(From + 1);
      const auto Fits = [&](size_t First) {
        for (size_t i = First; i < First + Length; ++i) {
          if (i >= Size || Used[i]) {
            return false;
          }
        }
        return true;
      };
      size_t Forward = ~0ULL, Backward = ~0ULL;
      for (size_t First = From; First < Size && Forward == ~0ULL; ++First) {
        Forward = Fits(First) ? First : ~0ULL;
      }
      for (size_t End = From + 1; End >= Lowest + Length && Backward == ~0ULL; --End) {
        Backward = Fits(End - Length) ? End - Length : ~0ULL;
      }
      const auto GotForward = Set->template ForwardScanForRange<true>(From, Length, Size).FoundElement;
      Expect(GotForward == Forward, "first free range", GotForward, Forward);
      const auto GotBackward = Set->template BackwardScanForRange<true>(From, Length, Lowest).FoundElement;
      Expect(GotBackward == Backward, "last free range", GotBackward, Backward);
    }
  }
  munmap(Pages, 3 * 4096);
}

int main() {
  Check<uint64_t>(20000);
  Check<uint32_t>(5000);
  Check<uint8_t>(5000);
}
