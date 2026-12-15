// Format of an ELF executable file

#define ELF_MAGIC 0x464C457FU // "\x7FELF" in little endian

// Values for elfhdr type
#define ELF_TYPE_EXEC 2 // must be loaded at its link address
#define ELF_TYPE_DYN  3 // can be loaded anywhere (marked by mkfs/relocs.c)

// File header
struct elfhdr {
  uint magic; // must equal ELF_MAGIC
  uchar elf[12];
  ushort type;
  ushort machine;
  uint version;
  uint64 entry;
  uint64 phoff;
  uint64 shoff;
  uint flags;
  ushort ehsize;
  ushort phentsize;
  ushort phnum;
  ushort shentsize;
  ushort shnum;
  ushort shstrndx;
};

// Program section header
struct proghdr {
  uint32 type;
  uint32 flags;
  uint64 off;
  uint64 vaddr;
  uint64 paddr;
  uint64 filesz;
  uint64 memsz;
  uint64 align;
};

// Values for Proghdr type
#define ELF_PROG_LOAD 1

// Section header (exec reads them to find relocations).
struct secthdr {
  uint32 name;
  uint32 type;
  uint64 flags;
  uint64 addr;
  uint64 offset;
  uint64 size;
  uint32 link;
  uint32 info; // for a RELA section: index of the section it patches
  uint64 addralign;
  uint64 entsize;
};

#define ELF_SHT_RELA  4 // section type: relocations with addends
#define ELF_SHF_ALLOC 2 // section flag: loaded into memory

// One relocation: "fix the value at address offset".
struct rela {
  uint64 offset; // link-time virtual address of the value to fix
  uint64 info;   // low 32 bits: relocation type
  uint64 addend;
};

#define ELF_R_TYPE(info) ((uint32)(info))

// RISC-V relocation types (used by exec.c and mkfs/relocs.c).
#define R_RISCV_NONE         0
#define R_RISCV_64           2  // absolute 64-bit address: exec fixes it
#define R_RISCV_BRANCH       16 // all the others below are relative to
#define R_RISCV_JAL          17 // pc or a difference of two addresses
#define R_RISCV_CALL         18 // inside the program, so they stay
#define R_RISCV_CALL_PLT     19 // correct when the whole program moves
#define R_RISCV_PCREL_HI20   23 // by the same amount.
#define R_RISCV_PCREL_LO12_I 24
#define R_RISCV_PCREL_LO12_S 25
#define R_RISCV_ADD8         33
#define R_RISCV_SUB64        40
#define R_RISCV_ALIGN        43
#define R_RISCV_RVC_BRANCH   44
#define R_RISCV_RVC_JUMP     45
#define R_RISCV_RELAX        51
#define R_RISCV_SUB6         52
#define R_RISCV_SET6         53
#define R_RISCV_SET8         54
#define R_RISCV_SET16        55
#define R_RISCV_SET32        56
#define R_RISCV_32_PCREL     57
#define R_RISCV_PLT32        59

// Flag bits for Proghdr flags
#define ELF_PROG_FLAG_EXEC  1
#define ELF_PROG_FLAG_WRITE 2
#define ELF_PROG_FLAG_READ  4
