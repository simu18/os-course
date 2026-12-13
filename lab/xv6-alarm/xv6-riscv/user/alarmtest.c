// Tests for the sigalarm(ticks, handler) / sigreturn() system calls.

#include "kernel/types.h"
#include "user/user.h"

static volatile int count; // how many times a handler ran
static volatile int depth; // how many handlers run right now
static volatile int bad;   // set to 1 if something went wrong
static volatile int fired; // for test3

// spin in user mode for about n timer ticks.
static void
spin(int n)
{
  int t0 = uptime();
  while (uptime() - t0 < n)
    ;
}

static void
periodic(void)
{
  count++;
  sigreturn();
}

// test0: the handler is called at all.
static void
test0(void)
{
  printf("test0 start\n");
  count = 0;
  sigalarm(2, periodic);
  int t0 = uptime();
  while (count == 0 && uptime() - t0 < 100) // give up after ~10 seconds
    ;
  sigalarm(0, 0);
  if (count > 0)
    printf("test0 passed (%d alarms)\n", count);
  else
    printf("test0 failed: the handler was never called\n");
}

// test1: after each handler the program continues exactly where it was,
// with all registers unchanged, and the alarm fires again and again.
static void
test1(void)
{
  printf("test1 start\n");
  count = 0;
  uint64 a = 0, b = 0, i;
  sigalarm(2, periodic);
  int t0 = uptime();
  // give up after ~30 seconds. uptime() is checked rarely, so most of
  // the time the loop runs only user code that the alarm can interrupt.
  for (i = 0; count < 10; i++) {
    if (i % 1000000 == 0 && uptime() - t0 > 300)
      break;
    a += i;     // a, b and i live in registers. if the alarm breaks
    b += 3 * i; // a register, the check after the loop fails.
  }
  sigalarm(0, 0);
  if (count < 10)
    printf("test1 failed: only %d alarms\n", count);
  else if (a != i * (i - 1) / 2 || b != 3 * a)
    printf("test1 failed: registers changed\n");
  else
    printf("test1 passed (%d alarms)\n", count);
}

static void
slow_handler(void)
{
  depth++;
  if (depth > 1)
    bad = 1; // the kernel called us again before we returned
  count++;
  spin(5); // longer than the alarm interval
  depth--;
  sigreturn();
}

// test2: the kernel must not call the handler again while it still runs.
static void
test2(void)
{
  printf("test2 start\n");
  count = 0;
  depth = 0;
  bad = 0;
  sigalarm(1, slow_handler);
  spin(30);
  sigalarm(0, 0);
  if (bad)
    printf("test2 failed: handler re-entered\n");
  else if (count == 0)
    printf("test2 failed: handler was never called\n");
  else
    printf("test2 passed (%d alarms)\n", count);
}

static void
flag_handler(void)
{
  fired = 1;
  sigreturn();
}

// test3: sigreturn() must give back the a0 register of the interrupted
// code (syscall() writes the return value into a0).
static void
test3(void)
{
  printf("test3 start\n");
  uint64 r;
  fired = 0;
  sigalarm(1, flag_handler);
  // put a magic value in a0 and loop (only in registers) until the
  // handler has run, then read a0 back.
  asm volatile("li a0, 0xac\n"
               "1: lw t0, 0(%1)\n"
               "beqz t0, 1b\n"
               "mv %0, a0\n"
               : "=r"(r)
               : "r"(&fired)
               : "a0", "t0", "memory");
  sigalarm(0, 0);
  if (r != 0xac)
    printf("test3 failed: a0 = 0x%lx, want 0xac\n", r);
  else
    printf("test3 passed\n");
}

// test4: sigalarm(0, 0) turns the alarm off.
static void
test4(void)
{
  printf("test4 start\n");
  count = 0;
  sigalarm(1, periodic);
  sigalarm(0, 0);
  count = 0;
  spin(10);
  if (count != 0)
    printf("test4 failed: handler called after sigalarm(0, 0)\n");
  else
    printf("test4 passed\n");
}

// test5: a child made by fork() does not get the parent's alarm.
static void
test5(void)
{
  printf("test5 start\n");
  count = 0;
  sigalarm(1, periodic);
  int pid = fork();
  if (pid == 0) {
    count = 0; // the parent may have got an alarm just before fork()
    spin(10);
    exit(count == 0 ? 0 : 1);
  }
  sigalarm(0, 0);
  int status = -1;
  wait(&status);
  if (status != 0)
    printf("test5 failed: child got the alarm\n");
  else
    printf("test5 passed\n");
}

int
main(int argc, char *argv[])
{
  test0();
  test1();
  test2();
  test3();
  test4();
  test5();
  printf("alarmtest finished\n");
  exit(0);
}
