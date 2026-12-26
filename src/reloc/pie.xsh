##! The relocation kinds a position-independent output needs from each processor: the word-sized absolute address that
##! becomes a dynamic relocation, the dynamic relocation that replaces it, and the narrower absolute ones that cannot.

use src.contracts.request
use src.reloc.amd64
use src.reloc.arm64

const R_X86_64_RELATIVE = 8
const R_AARCH64_RELATIVE = 1027
const R_X86_64_COPY = 5
const R_AARCH64_COPY = 1024

const R_X86_64_32 = 10
const R_X86_64_32S = 11
const R_X86_64_16 = 12
const R_X86_64_8 = 14
const R_AARCH64_ABS32 = 258
const R_AARCH64_ABS16 = 259
const R_AARCH64_MOVW_UABS_G3 = 269

## The relocation that stores a full address.
export pure absolute_64(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => amd64.R_X86_64_64
    request.Arm64 => arm64.R_AARCH64_ABS64
  }
}

## The dynamic relocation that adds the load address to its addend.
export pure relative(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => R_X86_64_RELATIVE
    request.Arm64 => R_AARCH64_RELATIVE
  }
}

## The dynamic relocation that fills a thread-local descriptor.
export pure tlsdesc(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => 36
    request.Arm64 => 1031
  }
}

## The dynamic relocation that writes an offset from the thread pointer into a slot.
export pure tpoff(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => 18
    request.Arm64 => 1030
  }
}

## The dynamic relocation that writes a module identifier into a thread-local block.
export pure dtpmod(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => 16
    request.Arm64 => 1028
  }
}

## The 64-bit offset from the start of a thread-local block, which the dynamic linker adds its module's base to.
export pure tls_offset(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => 17
    request.Arm64 => 1029
  }
}

## The dynamic relocation of one global offset table word.
export pure glob_dat(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => 6
    request.Arm64 => 1025
  }
}

## The dynamic relocation of one lazy procedure linkage table word.
export pure jump_slot(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => 7
    request.Arm64 => 1026
  }
}

## The dynamic relocation that copies a data symbol from a shared library into the executable.
export pure copy(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => R_X86_64_COPY
    request.Arm64 => R_AARCH64_COPY
  }
}

## The ABI's name of a PC-relative relocation, or null for any other kind.
export pure pcrel_name(machine: request.Machine, kind: Int) -> Str? {
  match machine {
    request.Amd64 => {
      if kind == 2 { return "R_X86_64_PC32" }
      if kind == 13 { return "R_X86_64_PC16" }
      if kind == 15 { return "R_X86_64_PC8" }
      if kind == 24 { return "R_X86_64_PC64" }
      if kind == 25 { return "R_X86_64_GOTOFF64" }
      null
    }
    request.Arm64 => {
      if kind == 275 { return "R_AARCH64_ADR_PREL_PG_HI21" }
      if kind == 276 { return "R_AARCH64_ADR_PREL_PG_HI21_NC" }
      null
    }
  }
}

## The ABI's name of an absolute relocation narrower than an address, or null for any other kind.
export pure narrow_absolute(machine: request.Machine, kind: Int) -> Str? {
  match machine {
    request.Amd64 => {
      if kind == R_X86_64_32 { return "R_X86_64_32" }
      if kind == R_X86_64_32S { return "R_X86_64_32S" }
      if kind == R_X86_64_16 { return "R_X86_64_16" }
      if kind == R_X86_64_8 { return "R_X86_64_8" }
      null
    }
    request.Arm64 => {
      if kind == R_AARCH64_ABS32 { return "R_AARCH64_ABS32" }
      if kind == R_AARCH64_ABS16 { return "R_AARCH64_ABS16" }
      if kind == R_AARCH64_MOVW_UABS_G3 { return "R_AARCH64_MOVW_UABS_G3" }
      null
    }
  }
}
