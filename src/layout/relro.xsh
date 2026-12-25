##! What a position-independent output adds to the layout: the base address, and which writable sections are
##! made read-only once the program has relocated itself.

use src.contracts.request

# The position of a read-only-after-relocation section among them, and the rank of one that is not.
const RELRO_ORDER = [".data.rel.ro", ".dynamic", ".fini_array", ".init_array", ".preinit_array", ".got"]
const NOT_RELRO = 9

## Whether the output is position-independent: it has base address 0 and relocates itself.
export pure position_independent(kind: request.OutputKind) -> Bool {
  match kind {
    request.Static => false
    request.Relocatable => false
    else => true
  }
}

## The order of a writable section within the RELRO region, or 9 when it does not belong to it.
export pure order(name: Str) -> Int {
  for index, member in RELRO_ORDER {
    if name == member { return index }
  }
  NOT_RELRO
}

## Whether the section named name is in the RELRO region.
export pure covers(name: Str) -> Bool {
  order(name) != NOT_RELRO
}

## Where a section of a read-only rank goes within its rank: the table of dynamic relocations first.
export pure leading(name: Str) -> Int {
  if name == ".rela.dyn" { 0 } else { 1 }
}
