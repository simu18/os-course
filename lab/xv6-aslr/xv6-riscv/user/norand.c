// norand prog [args...]: run prog without ASLR,
// like "setarch -R prog" on Linux.

#include "kernel/types.h"
#include "user/user.h"

int
main(int argc, char *argv[])
{
  if (argc < 2) {
    fprintf(2, "usage: norand prog [args...]\n");
    exit(1);
  }
  setaslr(0); // applies to the exec below
  exec(argv[1], argv + 1);
  fprintf(2, "norand: exec %s failed\n", argv[1]);
  exit(1);
}
