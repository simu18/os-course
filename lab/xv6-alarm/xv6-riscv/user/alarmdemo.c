// Visual demo of sigalarm/sigreturn.
// usage: alarmdemo [ticks]   (default 5)
// The main loop prints dots. Every `ticks` timer ticks the kernel
// interrupts it and runs handler(), which prints "alarm!".

#include "kernel/types.h"
#include "user/user.h"

static volatile int n; // how many times the handler ran

static void
handler(void)
{
  n++;
  printf("\nalarm! %d\n", n);
  sigreturn(); // go back to the place where main() was interrupted
}

int
main(int argc, char *argv[])
{
  int ticks = 5;
  if (argc > 1)
    ticks = atoi(argv[1]);

  printf("alarmdemo: handler every %d ticks\n", ticks);
  sigalarm(ticks, handler);

  for (int i = 0; n < 5; i++) {
    if (i % 10000000 == 0)
      write(1, ".", 1);
  }

  sigalarm(0, 0); // turn the alarm off
  printf("\nalarmdemo: done, %d alarms\n", n);
  exit(0);
}
