// Tests for ASLR.
//
// "aslrtest child" is used by the tests: it writes where its code,
// data, stack and heap are to stdout (as binary numbers) and exits.

#include "kernel/types.h"
#include "kernel/riscv.h"
#include "user/user.h"

#define RUNS 8

struct layout {
  uint64 code;  // address of main
  uint64 data;  // address of a global variable
  uint64 stack; // address of a local variable
  uint64 heap;  // sbrk(0): where the heap starts
};

int main(int argc, char *argv[]);
int global = 7;

// initialized pointers: the linker stores absolute addresses here,
// so exec() must fix them when the program is moved.
char *names[] = {"zero", "one", "two"};
int inc(int x);
int twice(int x);
int (*ops[])(int) = {inc, twice};
void *mainptr = (void *)main;

int
inc(int x)
{
  return x + 1;
}

int
twice(int x)
{
  return 2 * x;
}

static void
fail(char *msg)
{
  printf("FAILED: %s\n", msg);
  exit(1);
}

// run "aslrtest child" n times, read each child's layout.
static void
sample(struct layout *out, int n)
{
  for (int i = 0; i < n; i++) {
    int fds[2];
    if (pipe(fds) < 0)
      fail("pipe");
    int pid = fork();
    if (pid < 0)
      fail("fork");
    if (pid == 0) {
      close(1);
      dup(fds[1]); // the child's stdout is the pipe
      close(fds[0]);
      close(fds[1]);
      char *argv[] = {"aslrtest", "child", 0};
      exec("/aslrtest", argv);
      exit(1);
    }
    close(fds[1]);
    if (read(fds[0], &out[i], sizeof(out[i])) != sizeof(out[i]))
      fail("child did not report its layout");
    close(fds[0]);
    wait(0);
  }
}

// 1 if field f has more than one value among the n layouts.
static int
varies(struct layout *l, int n, int f)
{
  for (int i = 1; i < n; i++)
    if (((uint64 *)&l[i])[f] != ((uint64 *)&l[0])[f])
      return 1;
  return 0;
}

struct layout fixed; // the layout without ASLR (from test0)

// without ASLR every run has the same layout.
void
test0(void)
{
  struct layout l[3];
  printf("test0 start\n");
  if (setaslr(0) != 1)
    fail("ASLR should be on by default");
  sample(l, 3);
  setaslr(1);
  for (int f = 0; f < 4; f++)
    if (varies(l, 3, f))
      fail("layout changed although ASLR was off");
  fixed = l[0];
  printf("test0 passed\n");
}

// with ASLR code, data, stack and heap move on every exec.
void
test1(void)
{
  struct layout l[RUNS];
  char *what[] = {"code", "data", "stack", "heap"};
  printf("test1 start\n");
  sample(l, RUNS);
  for (int f = 0; f < 4; f++)
    if (!varies(l, RUNS, f)) {
      printf("%s address is the same in %d runs\n", what[f], RUNS);
      fail("not random");
    }
  for (int i = 0; i < RUNS; i++) {
    // the whole program moves by whole pages, code and data together.
    uint64 shift = l[i].code - fixed.code;
    if (shift % PGSIZE != 0 || l[i].data - fixed.data != shift)
      fail("code and data did not move by the same whole pages");
    if (l[i].code < PGSIZE)
      fail("code in page 0");
    if (!(l[i].data < l[i].stack && l[i].stack < l[i].heap))
      fail("regions are not in order code/data < stack < heap");
  }
  printf("test1 passed\n");
}

// fork() keeps the layout and the ASLR setting.
void
test2(void)
{
  printf("test2 start\n");
  setaslr(0);
  uint64 before = (uint64)&global;
  int pid = fork();
  if (pid == 0) {
    if (setaslr(1) != 0) // the child inherited "off"
      exit(1);
    exit((uint64)&global == before ? 0 : 2);
  }
  int st;
  wait(&st);
  setaslr(1);
  if (st == 1)
    fail("child did not inherit the ASLR setting");
  if (st != 0)
    fail("child has a different layout");
  printf("test2 passed\n");
}

// pointers stored in data still work after the program was moved.
void
test3(void)
{
  printf("test3 start\n");
  if (strcmp(names[0], "zero") || strcmp(names[2], "two"))
    fail("string pointers in a global array are wrong");
  if (ops[0](41) != 42 || ops[1](21) != 42)
    fail("function pointers in a global array are wrong");
  if (mainptr != (void *)main)
    fail("stored address of main is wrong");
  printf("test3 passed\n");
}

// page 0 is not mapped any more: a null pointer access kills the process.
void
test4(void)
{
  printf("test4 start\n");
  int pid = fork();
  if (pid == 0) {
    volatile char *p = 0;
    printf("%d", *p); // must not get past this
    exit(0);
  }
  int st;
  wait(&st);
  if (st != -1)
    fail("reading address 0 did not kill the process");
  printf("test4 passed\n");
}

// the heap still grows, eagerly and lazily, from its random start.
void
test5(void)
{
  printf("test5 start\n");
  char *a = sbrk(PGSIZE);
  if (a == SBRK_ERROR)
    fail("sbrk");
  a[0] = 1;
  a[PGSIZE - 1] = 2;
  char *b = sbrklazy(4 * PGSIZE);
  if (b == SBRK_ERROR || b != a + PGSIZE)
    fail("sbrklazy");
  b[0] = 3;
  b[4 * PGSIZE - 1] = 4; // page faults, kernel allocates lazily
  if (a[0] != 1 || a[PGSIZE - 1] != 2 || b[0] != 3 || b[4 * PGSIZE - 1] != 4)
    fail("heap memory lost its values");
  sbrk(-5 * PGSIZE);
  printf("test5 passed\n");
}

int
main(int argc, char *argv[])
{
  if (argc == 2 && strcmp(argv[1], "child") == 0) {
    int local = 0;
    struct layout l = {(uint64)main, (uint64)&global, (uint64)&local,
                       (uint64)sbrk(0)};
    write(1, &l, sizeof(l));
    exit(0);
  }
  test0();
  test1();
  test2();
  test3();
  test4();
  test5();
  printf("aslrtest finished\n");
  exit(0);
}
