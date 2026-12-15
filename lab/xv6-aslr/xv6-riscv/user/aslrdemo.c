// Print where each part of this program is in memory.
// Run it a few times: with ASLR the addresses change on every run.
// "norand aslrdemo" runs it without ASLR: then they are always the same.

#include "kernel/types.h"
#include "user/user.h"

int global = 1;      // data
char *msg = "hello"; // a pointer that exec() had to relocate

int
main(int argc, char *argv[])
{
  int local = 0;           // stack
  char *heap = malloc(16); // heap

  printf("code   main     %p\n", main);
  printf("data   &global  %p\n", &global);
  printf("rodata msg      %p\n", msg);
  printf("stack  &local   %p\n", &local);
  printf("heap   malloc   %p\n", heap);
  exit(0);
}
