##! Joins every feature's Part into the linker's own object, which later stages place, relocate and write like any input.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.linker.boundaries
use src.linker.buildid
use src.linker.commons
use src.linker.got

pure shifted(symbol: object.Symbol, base: Int) -> object.Symbol {
  match symbol.place {
    object.InSection(index) => {...symbol, place: object.InSection(index + base)}
    else => symbol
  }
}

## Joins parts in order. Local symbols come first, as in every object.
export pure join(parts: List[linker.Part], machine: request.Machine) -> object.Object {
  var sections = [object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")]
  var locals: List[object.Symbol] = []
  var globals: List[object.Symbol] = []
  var positions: List[List[Int]] = []
  let local_count = [symbol for part in parts for symbol in part.symbols if symbol.bind == abi.STB_LOCAL].len()
  for part in parts {
    var moved: List[Int] = []
    for symbol in part.symbols {
      if symbol.bind == abi.STB_LOCAL {
        moved += [locals.len()]
        locals += [shifted(symbol, sections.len())]
      } else {
        moved += [local_count + globals.len()]
        globals += [shifted(symbol, sections.len())]
      }
    }
    positions += [moved]
    sections += part.sections
  }
  var relocations: List[List[object.Relocation]] = [[]]
  for index, part in parts {
    for entries in part.relocations {
      relocations += [[{...entry, symbol: positions[index][entry.symbol]} for entry in entries]]
    }
  }
  object.Object(name: "<linker>", machine: machine, sections: sections, symbols: locals + globals, first_global: locals.len(), relocations: relocations)
}

## The linker's object, given the names the inputs define.
## merged goes first: src/layout/merge.xsh numbers its sections from FIRST_SECTION.
export pure linker_object(objects: List[object.Object], sites: Map[plan.Site], machine: request.Machine, merged: linker.Part, frames: linker.Part, id: request.BuildId) -> object.Object {
  join([
    merged,
    frames,
    commons.part(objects, sites),
    buildid.part(id),
    boundaries.part(objects, sites),
    got.part(objects, sites, machine),
  ], machine)
}
