##! What a static PIE adds to the linker's object so that it relocates itself: its dynamic relocations and its dynamic section.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.linker.dynamic
use src.linker.relative

## The parts to join after the others. base is the object the others make, which the parts refer to by section.
export pure parts(objects: List[object.Object], base: object.Object, sites: Map[plan.Site], machine: request.Machine, wanted: request.Request) -> Result[List[linker.Part], failure.LinkError] {
  let table = relative.part(objects, base, [dynamic.TABLE_SYMBOL], sites, machine, wanted.z_text)?
  let init_name = wanted.init ?? "_init"
  let fini_name = wanted.fini ?? "_fini"
  let facts = dynamic.Facts(
    relocations: table.count,
    arrays: dynamic.array_sections(objects),
    init: init_name in sites,
    fini: fini_name in sites,
    now: wanted.z_now ?? false,
    spare: wanted.spare_dynamic_tags,
    init_name: init_name,
    fini_name: fini_name,
  )
  let section = dynamic.part(dynamic.static_pie_entries(facts), machine, "_DYNAMIC" in sites, !wanted.z_rodynamic)?
  # The dynamic section header links to a string table even when no dynamic symbol or name exists; the table holds only
  # the null byte, as the donor's and lld's do.
  let dynstr = object.Section(name: ".dynstr", kind: abi.SHT_STRTAB, flags: abi.SHF_ALLOC, align: 1, entry_size: 0, size: 1, link: 0, info: 0, data: b"\0")
  Ok([table.part, section, linker.Part(sections: [dynstr], symbols: [], relocations: [[]])])
}
