use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.arrange
use src.layout.segments as segs
use src.layout.placement

pure jobject() -> object.Object {
  let null_section = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let data = object.Section(name: ".data", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 8, entry_size: 0, size: 8, link: 0, info: 0, data: bytes.zero(8)?)
  let foo = object.Section(name: ".foo", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 8, entry_size: 0, size: 8, link: 0, info: 0, data: bytes.zero(8)?)
  let ptr = object.Symbol(name: "ptr", value: 0, size: 8, bind: abi.STB_GLOBAL, kind: 1, visibility: 0, place: object.InSection(2))
  object.Object(name: "x.o",  machine: request.Amd64,  sections: [null_section, data, foo],  symbols: object.columns_of_symbols([ptr]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], [], []]))
}

test a_requested_section_start_sets_that_sections_address_without_aligning_it {
  var starts: Map[Int] = {}
  starts[".foo"] = 1048577
  let laid = arrange.arrange(plan.Resolution(objects: [jobject()], sites: {}), request.Amd64, request.Limits(), request.Pie, false, segs.Options(), placement.Settings(section_start: starts))?
  let foo = [chunk for chunk in laid.chunks if chunk.name == ".foo"]
  assert foo.len() == 1
  assert foo[0].address == 1048577
  assert foo[0].offset % 4096 == foo[0].address % 4096
  assert (laid.addresses[0][2] ?? -1) == 1048577
  assert laid.addresses[0][1] != null
}
