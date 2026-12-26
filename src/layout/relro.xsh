##! What a position-independent output adds to the layout: the base address, and which writable sections are
##! made read-only once the program has relocated itself.

use src.contracts.request

# The position of a read-only-after-relocation section among them, and the rank of one that is not.
const RELRO_ORDER = [".data.rel.ro", ".dynamic", ".fini_array", ".init_array", ".preinit_array", ".got", ".toc", ".openbsd.randomdata"]
const NOT_RELRO = 9

pure data_relro(name: Str) -> Bool {
  name.ends_with(".rel.ro") or name.ends_with(".rel.ro.hot") or name.ends_with(".rel.ro.unlikely")
}

## Whether the output is position-independent: it has base address 0 and relocates itself.
export pure position_independent(kind: request.OutputKind) -> Bool {
  match kind {
    request.Static => false
    request.Relocatable => false
    request.Exec => false
    else => true
  }
}

## The order of a writable section within the RELRO region, or 9 when it does not belong to it.
export pure order(name: Str) -> Int {
  if data_relro(name) { return 0 }
  for index, member in RELRO_ORDER[1..] {
    if name == member { return index + 1 }
  }
  NOT_RELRO
}

## Whether the section named name is in the RELRO region.
export pure covers(name: Str) -> Bool {
  order(name) != NOT_RELRO
}

## The position of a writable section when the procedure linkage table words are made read-only too.
export pure order_with_plt(name: Str, plt: Bool) -> Int {
  if !plt { return order(name) }
  if data_relro(name) { return 0 }
  if name == ".dynamic" { return 1 }
  if name == ".got.plt" { return 2 }
  if name == ".fini_array" { return 3 }
  if name == ".init_array" { return 4 }
  if name == ".preinit_array" { return 5 }
  if name == ".got" { return 6 }
  if name == ".toc" or name == ".openbsd.randomdata" { return 7 }
  NOT_RELRO
}

## Whether the section named name is in the RELRO region when the procedure linkage table is or is not.
export pure covers_with_plt(name: Str, plt: Bool) -> Bool {
  order_with_plt(name, plt) != NOT_RELRO
}

## Where a section of a read-only rank goes within its rank: the interpreter and dynamic tables first.
export pure leading(name: Str) -> Int {
  if name == ".interp" { return 0 }
  if name == ".rela.dyn" { return 1 }
  if name == ".rela.plt" { return 2 }
  if name == ".hash" { return 3 }
  if name == ".gnu.hash" { return 4 }
  if name == ".dynsym" { return 5 }
  if name == ".dynstr" { return 6 }
  if name == ".gnu.version" { return 7 }
  if name == ".gnu.version_d" { return 8 }
  if name == ".gnu.version_r" { return 9 }
  10
}
