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
use src.linker.dynamicout
use src.linker.got
use src.linker.packagemeta
use src.layout.section_order
use src.linker.staticpie
use src.linker.versioning
use src.io.inputs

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
  var relocations: List[object.RelocationColumns] = [object.empty_relocations()]
  for index, part in parts {
    for entries in part.relocations {
      relocations += [object.columns_of_relocations([{...entry, symbol: positions[index][entry.symbol]} for entry in entries])]
    }
  }
  object.Object(name: "<linker>", machine: machine, sections: sections, symbols: object.columns_of_symbols(locals + globals), first_global: locals.len(), relocations: relocations)
}

## The linker's object, given the names the inputs define. The symbols of `--defsym` replace what the linker would define
## under their names. A static PIE also gets its dynamic relocations and dynamic section, which depend on what the other
## parts hold, so they are made from a first join of those.
## merged goes first: src/layout/merge.xsh numbers its sections from FIRST_SECTION.
export pure linker_object(objects: List[object.Object], sites: Map[plan.Site], machine: request.Machine, merged: linker.Part, frames: linker.Part, properties: linker.Part, wanted: request.Request, libraries: List[inputs.DynamicInput] = [], slots: Map[Int] = {}, applied: versioning.Applied? = null, provided: linker.Part = linker.Part(sections: [], symbols: [], relocations: []), plt_bti: Bool = false, plt_pac: Bool = false, live: Map[Bool]? = null, prebuilt: versioning.ImportIndex? = null) -> Result[object.Object, failure.LinkError] {
  let dynamic = wanted.output_kind is request.Pie or wanted.output_kind is request.Shared or wanted.output_kind is request.Exec
  let got_part = got.part(objects, sites, machine, dynamic, got.relaxes_tlsld(machine, wanted.output_kind, wanted.relax))
  let edges = boundaries.part(objects + [defsym.target_references(wanted.defsyms, machine)], sites, wanted.physical_image_base != null, true, wanted.start_stop, wanted.z_start_stop_visibility_protected)
  let defined_edges = edges.symbols + [symbol for symbol in got_part.symbols if symbol.name != "" and !(symbol.place is object.Undefined)]
  let commons_part = commons.part(objects, sites)
  let commons_base = 1 + merged.sections.len() + frames.sections.len() + properties.sections.len()
  var common_storage: List[object.Symbol] = []
  for symbol in commons_part.symbols {
    let local = match symbol.place {
      object.InSection(index) => index
      else => 0
    }
    common_storage += [{...symbol, place: object.InObject(objects.len(), commons_base + local)}]
  }
  let aliases = defsym.part(objects, sites, defined_edges, wanted.defsyms, false, common_storage)?
  let exports_requested = wanted.export_dynamic or !wanted.dynamic_list.is_empty() or wanted.dynamic_list_data
  let dynamic_tables = dynamic or (wanted.output_kind is request.Static and exports_requested)
  let parts = [
    merged,
    frames,
    properties,
    commons_part,
    buildid.part(wanted.build_id),
    packagemeta.part(wanted.package_metadata),
    defsym.unshadowed(edges, aliases),
    got_part,
    aliases,
    section_order.symbols_part(wanted),
    provided,
  ]
  if wanted.output_kind == request.StaticPie { return Ok(join(parts + staticpie.parts(objects, join(parts, machine), sites, machine, wanted)?, machine)) }
  if !dynamic_tables {
    let linker_path = wanted.dynamic_linker ?? ""
    if linker_path != "" { return Ok(join(parts + [dynamicout.interpreter(linker_path)], machine)) }
    return Ok(join(parts, machine))
  }
  let base = join(parts, machine)
  let extra = aliases.symbols + provided.symbols + commons_part.symbols + edges.symbols
  Ok(join(parts + dynamicout.parts(objects, base, sites, machine, wanted, libraries, slots, applied, extra, plt_bti, plt_pac, live, prebuilt)?, machine))
}
