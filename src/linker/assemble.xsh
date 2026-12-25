##! Joins every feature's Part into the linker's own object, which later stages place, relocate and write like any input.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.linker.boundaries
use src.linker.buildid
use src.linker.commons
use src.linker.defsym
use src.io.inputs
use src.linker.dynamicout
use src.linker.got
use src.linker.staticpie
use src.version.assign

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

## The linker's object, given the names the inputs define. The symbols of `--defsym` replace what the linker would define
## under their names. A static PIE also gets its dynamic relocations and dynamic section, which depend on what the other
## parts hold, so they are made from a first join of those.
## merged goes first: src/layout/merge.xsh numbers its sections from FIRST_SECTION.
export pure linker_object(objects: List[object.Object], sites: Map[plan.Site], machine: request.Machine, merged: linker.Part, frames: linker.Part, properties: linker.Part, wanted: request.Request, libraries: List[inputs.DynamicInput] = [], slots: Map[Int] = {}, lists: List[assign.Listing] = []) -> Result[object.Object, failure.LinkError] {
  let edges = boundaries.part(objects + [defsym.target_references(wanted.defsyms, machine)], sites, wanted.start_stop, wanted.z_start_stop_visibility_protected)
  let aliases = defsym.part(objects, sites, edges.symbols, wanted.defsyms)?
  let dynamic_output = wanted.output_kind is request.Pie or wanted.output_kind is request.Shared
  let exports_requested = wanted.export_dynamic or !wanted.dynamic_list.is_empty() or wanted.dynamic_list_data
  let static_needs_tables = wanted.output_kind is request.Static and (!libraries.is_empty() or wanted.dynamic_linker != null or exports_requested)
  let dynamic_got = dynamic_output or (wanted.output_kind is request.Static and (!libraries.is_empty() or wanted.dynamic_linker != null))
  let parts = [
    merged,
    frames,
    properties,
    commons.part(objects, sites),
    buildid.part(wanted.build_id),
    defsym.unshadowed(edges, aliases),
    got.part(objects, sites, machine, dynamic_got),
    aliases,
  ]
  if wanted.output_kind == request.StaticPie { return Ok(join(parts + staticpie.parts(objects, join(parts, machine), sites, machine, wanted)?, machine)) }
  if !(dynamic_output or static_needs_tables) { return Ok(join(parts, machine)) }
  let base = join(parts, machine)
  Ok(join(parts + dynamicout.parts(objects, base, sites, machine, wanted, libraries, slots, lists)?, machine))
}
