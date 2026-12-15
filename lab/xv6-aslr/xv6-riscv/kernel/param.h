#define NPROC       64                // maximum number of processes
#define NCPU        8                 // maximum number of CPUs
#define NOFILE      16                // open files per process
#define NFILE       100               // open files per system
#define NINODE      50                // maximum number of active i-nodes
#define NDEV        10                // maximum major device number
#define ROOTDEV     1                 // device number of file system root disk
#define MAXARG      32                // max exec arguments
#define MAXOPBLOCKS 10                // max # of blocks any FS op writes
#define LOGBLOCKS   (MAXOPBLOCKS * 3) // max data blocks in on-disk log
#define NBUF        (MAXOPBLOCKS * 3) // size of disk block cache
#define FSSIZE      2000              // size of file system in blocks
#define MAXPATH     128               // maximum file path name
#define USERSTACK   1                 // user stack pages

// ASLR: how many random bits each region of a new program gets.
// Every region is shifted by a random number of whole pages.
// The defaults keep the whole layout under 64 MiB, because the
// standard usertests (sbrkmuch) expect the heap to start below 100 MiB.
#define ASLR_CODE_BITS  13 // code+data base: 1..8192 pages (up to 32 MiB)
#define ASLR_STACK_BITS 12 // unmapped gap before the stack (up to 16 MiB)
#define ASLR_HEAP_BITS  12 // gap between stack and heap (up to 16 MiB)
