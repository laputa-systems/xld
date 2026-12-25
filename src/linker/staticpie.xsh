##! What a static PIE adds to the linker's object so that it relocates itself: its dynamic relocations and its dynamic section.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.initfini
use src.linker.dynamic
use src.linker.relative

# The array sections that some loaded input has, by output name.
pure array_sections(objects: List[object.Object]) -> Map[Bool] {
  var found: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      let array = initfini.output_name(section.name, section.kind)
      if array != null { found[array] = true }
    }
  }
  found
}

## The parts to join after the others. base is the object the others make, which the parts refer to by section.
export pure parts(objects: List[object.Object], base: object.Object, sites: Map[plan.Site], machine: request.Machine, wanted: request.Request) -> Result[List[linker.Part], failure.LinkError] {
  let table = relative.part(objects, base, [dynamic.TABLE_SYMBOL], sites, machine, wanted.z_text)?
  let init_name = wanted.init ?? "_init"
  let fini_name = wanted.fini ?? "_fini"
  let facts = dynamic.Facts(
    relocations: table.count,
    arrays: array_sections(objects),
    init: init_name in sites,
    fini: fini_name in sites,
    now: wanted.z_now ?? false,
    spare: wanted.spare_dynamic_tags,
    init_name: init_name,
    fini_name: fini_name,
  )
  let section = dynamic.part(dynamic.static_pie_entries(facts), machine, "_DYNAMIC" in sites, !wanted.z_rodynamic)?
  Ok([table.part, section])
}
