// Pseudo-random numbers for ASLR.
//
// QEMU's virt machine has no hardware random number generator that
// xv6 can use, so this is xorshift64* seeded from the time CSR (the
// number of timer cycles since power on). Every call also mixes in
// the current time, so the numbers depend on exactly when each
// program is started. This is good enough to make addresses differ
// between runs, but it is not cryptographically strong.

#include "types.h"
#include "param.h"
#include "riscv.h"
#include "spinlock.h"
#include "defs.h"

static struct spinlock randlock;
static uint64 state;

void
randinit(void)
{
  initlock(&randlock, "rand");
  state = r_time() ^ 0x9E3779B97F4A7C15ULL; // the constant avoids state 0
}

// return a random number in [0, 2^bits).
uint64
randbits(int bits)
{
  uint64 x;

  if (bits <= 0)
    return 0;

  acquire(&randlock);
  state ^= r_time(); // new entropy: the exact moment of this call
  x = state;
  x ^= x >> 12; // xorshift64* step
  x ^= x << 25;
  x ^= x >> 27;
  if (x == 0)
    x = 0x9E3779B97F4A7C15ULL;
  state = x;
  release(&randlock);

  x *= 0x2545F4914F6CDD1DULL;
  return x >> (64 - bits); // the high bits are the best mixed
}
