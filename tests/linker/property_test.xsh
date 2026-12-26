use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.elf.gnu_note
use src.elf.shared as elfshared
use src.layout.arrange
use src.linker.property

const AND_FEATURE = 3221225474
const ISA_NEEDED = 3221258242
const ISA_USED = 3221258243
const OR_AND_KEY = 3221291008
const ARM64_AND = 3221225472

pure word(value: Int) -> Bytes {
  match bytes.pack_le(value, 4) {
    Ok(packed) => packed
    Err(_) => b"\0\0\0\0"
  }
}

pure note(entries: List[property.Entry]) -> Bytes {
  var pieces: List[Bytes] = [word(4), word(16 * entries.len()), word(5), b"GNU\0"]
  for entry in entries {
    pieces += [word(entry.key), word(4), word(entry.value), b"\0\0\0\0"]
  }
  bytes.concat(pieces)
}

pure note_section(name: Str, data: Bytes) -> object.Section {
  object.Section(name: name, kind: abi.SHT_NOTE, flags: abi.SHF_ALLOC, align: 8, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

pure null_section() -> object.Section {
  object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure unit(name: Str, machine: request.Machine, notes: List[Bytes]) -> object.Object {
  var sections: List[object.Section] = [null_section()]
  var relocations: List[List[object.Relocation]] = [[]]
  for content in notes {
    sections += [note_section(property.SECTION, content)]
    relocations += [[]]
  }
  object.Object(name: name,  machine: machine,  sections: sections,  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections(relocations))
}

pure plain() -> request.Request {
  request.Request(inputs: [], limits: request.Limits())
}

pure entry(key: Int, value: Int) -> property.Entry {
  property.Entry(key: key, value: value)
}

test x86_properties_fold_and_the_input_notes_are_discarded {
  let a = unit("a.o", request.Amd64, [note([entry(AND_FEATURE, 3), entry(ISA_USED, 3), entry(OR_AND_KEY, 1)])])
  let b = unit("b.o", request.Amd64, [note([entry(AND_FEATURE, 1), entry(ISA_USED, 8), entry(OR_AND_KEY, 4)])])
  let built = property.construct([a, b], request.Amd64, plain())
  assert built.part.sections.len() == 1
  let out = built.part.sections[0]
  assert out.name == ".note.gnu.property"
  assert out.kind == abi.SHT_NOTE
  assert out.flags == abi.SHF_ALLOC
  assert out.align == 8
  let expected = bytes.concat([
    word(4), word(48), word(5), b"GNU\0",
    word(AND_FEATURE), word(4), word(1), b"\0\0\0\0",
    word(ISA_USED), word(4), word(11), b"\0\0\0\0",
    word(OR_AND_KEY), word(4), word(5), b"\0\0\0\0",
  ])
  assert out.size == expected.len()
  assert out.data == expected
  assert built.part.relocations == [[]]
  assert built.objects[0].sections[1].kind == abi.SHT_NULL
  assert built.objects[0].sections[1].size == 0
  assert built.objects[0].sections[1].data == b""
  assert built.objects[1].sections[1].kind == abi.SHT_NULL
  assert built.objects[1].sections[1].data == b""
}

test an_object_without_the_property_clears_and_properties_and_zero_values_drop {
  let a = unit("a.o", request.Amd64, [note([entry(AND_FEATURE, 3), entry(ISA_USED, 3), entry(OR_AND_KEY, 1)])])
  let b = unit("b.o", request.Amd64, [note([entry(AND_FEATURE, 1), entry(ISA_USED, 8), entry(OR_AND_KEY, 4)])])
  let c = unit("c.o", request.Amd64, [])
  let built = property.construct([a, b, c], request.Amd64, plain())
  let out = built.part.sections[0]
  let expected = bytes.concat([word(4), word(16), word(5), b"GNU\0", word(ISA_USED), word(4), word(11), b"\0\0\0\0"])
  assert out.data == expected
}

test a_zero_property_leaves_no_section {
  let zero = unit("z.o", request.Amd64, [note([entry(AND_FEATURE, 0)])])
  let built = property.construct([zero], request.Amd64, plain())
  assert built.part.sections.is_empty()
  assert property.part([unit("a.o", request.Amd64, [])], request.Amd64, plain()).sections.is_empty()
}

test x86_options_add_feature_and_isa_entries {
  let none = unit("a.o", request.Amd64, [])
  let ibt = property.folded([none], request.Amd64, {...plain(), z_ibt: true})
  assert ibt == [entry(AND_FEATURE, 1)]
  let shstk = property.folded([none], request.Amd64, {...plain(), z_shstk: true})
  assert shstk == [entry(AND_FEATURE, 2)]
  let both = property.folded([none], request.Amd64, {...plain(), z_ibt: true, z_shstk: true})
  assert both == [entry(AND_FEATURE, 3)]
  let isa = property.folded([none], request.Amd64, {...plain(), z_x86_64_isa_level: 4})
  assert isa == [entry(ISA_NEEDED, 4)]
  let existing = unit("b.o", request.Amd64, [note([entry(ISA_NEEDED, 1), entry(ISA_USED, 0)])])
  let merged = property.folded([existing], request.Amd64, {...plain(), z_x86_64_isa_level: 8})
  assert merged == [entry(ISA_NEEDED, 9)]
}

test arm64_features_fold_and_options_act_on_them {
  let a = unit("a.o", request.Arm64, [note([entry(ARM64_AND, 3)])])
  let b = unit("b.o", request.Arm64, [note([entry(ARM64_AND, 1)])])
  assert property.folded([a, b], request.Arm64, plain()) == [entry(ARM64_AND, 1)]
  let c = unit("c.o", request.Arm64, [])
  assert property.folded([a, b, c], request.Arm64, plain()).is_empty()
  let bti = unit("bti.o", request.Arm64, [note([entry(ARM64_AND, 1)])])
  assert property.folded([bti], request.Arm64, {...plain(), z_force_bti: true, z_pac_plt: true}) == [entry(ARM64_AND, 3)]
  assert property.folded([bti], request.Arm64, {...plain(), z_pac_plt: true}) == [entry(ARM64_AND, 3)]
  let gcs = {...plain(), z_gcs: request.GcsAlways}
  assert property.folded([bti], request.Arm64, gcs) == [entry(ARM64_AND, 5)]
  let cleared = property.folded([unit("g.o", request.Arm64, [note([entry(ARM64_AND, 7)])])], request.Arm64, {...plain(), z_gcs: request.GcsNever})
  assert cleared == [entry(ARM64_AND, 3)]
}

test x86_cet_report_matches_the_donor_text {
  let a = unit("a.o", request.Amd64, [])
  let warning = property.construct([a], request.Amd64, {...plain(), z_cet_report: request.ReportWarning})
  assert [found.message for found in warning.diagnostics] == [
    "a.o: -cet-report=warning: missing GNU_PROPERTY_X86_FEATURE_1_IBT",
    "a.o: -cet-report=warning: missing GNU_PROPERTY_X86_FEATURE_1_SHSTK",
  ]
  assert [found.warning for found in warning.diagnostics] == [true, true]
  let error = property.construct([a], request.Amd64, {...plain(), z_cet_report: request.ReportError})
  assert [found.message for found in error.diagnostics] == [
    "a.o: -cet-report=error: missing GNU_PROPERTY_X86_FEATURE_1_IBT",
    "a.o: -cet-report=error: missing GNU_PROPERTY_X86_FEATURE_1_SHSTK",
  ]
  assert [found.warning for found in error.diagnostics] == [false, false]
  let half = unit("half.o", request.Amd64, [note([entry(AND_FEATURE, 1)])])
  let one = property.construct([half], request.Amd64, {...plain(), z_cet_report: request.ReportWarning})
  assert [found.message for found in one.diagnostics] == ["half.o: -cet-report=warning: missing GNU_PROPERTY_X86_FEATURE_1_SHSTK"]
  let quiet = property.construct([a], request.Amd64, {...plain(), z_ibt: true})
  assert quiet.diagnostics.is_empty()
  let none = property.construct([a], request.Amd64, {...plain(), z_cet_report: request.ReportNone})
  assert none.diagnostics.is_empty()
}

test arm64_reports_and_their_defaults {
  let plain_unit = unit("a.o", request.Arm64, [])
  let forced = property.construct([plain_unit], request.Arm64, {...plain(), z_force_bti: true})
  assert [found.message for found in forced.diagnostics] == ["a.o: -z bti-report=warning: missing GNU_PROPERTY_AARCH64_FEATURE_1_BTI"]
  assert forced.diagnostics[0].warning
  let silent = property.construct([plain_unit], request.Arm64, {...plain(), z_force_bti: true, z_bti_report: request.ReportNone})
  assert silent.diagnostics.is_empty()
  let error = property.construct([plain_unit], request.Arm64, {...plain(), z_bti_report: request.ReportError})
  assert error.diagnostics == [property.Diagnostic(message: "a.o: -z bti-report=error: missing GNU_PROPERTY_AARCH64_FEATURE_1_BTI", warning: false)]
  let gcs = property.construct([plain_unit], request.Arm64, {...plain(), z_gcs: request.GcsAlways})
  assert [found.message for found in gcs.diagnostics] == ["a.o: -z gcs-report=warning: missing GNU_PROPERTY_AARCH64_FEATURE_1_GCS"]
  let has_bti = unit("b.o", request.Arm64, [note([entry(ARM64_AND, 1)])])
  let ok = property.construct([has_bti], request.Arm64, {...plain(), z_force_bti: true})
  assert ok.diagnostics.is_empty()
}

test arrange_drops_input_notes_and_covers_the_output_note {
  let note_unit = unit("a.o", request.Amd64, [note([entry(AND_FEATURE, 1)])])
  let empty = arrange.arrange(plan.Resolution(objects: [note_unit], sites: {}), request.Amd64, request.Limits())?
  assert empty.chunks.is_empty()
  let built = property.construct([note_unit], request.Amd64, plain())
  let linker_object = object.Object(
    name: "<linker>", 
    machine: request.Amd64, 
    sections: [null_section()] + built.part.sections, 
    symbols: object.columns_of_symbols([]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[]] + built.part.relocations), 
  )
  let laid = arrange.arrange(plan.Resolution(objects: built.objects + [linker_object], sites: {}), request.Amd64, request.Limits())?
  assert [chunk.name for chunk in laid.chunks] == [".note.gnu.property"]
  let chunk = laid.chunks[0]
  let property_segments = laid.segments |> where .kind == abi.PT_GNU_PROPERTY
  assert property_segments.len() == 1
  assert property_segments[0].flags == abi.PF_R
  assert property_segments[0].offset == chunk.offset
  assert property_segments[0].address == chunk.address
  assert property_segments[0].file_size == chunk.size
  assert property_segments[0].memory_size == chunk.size
  assert property_segments[0].align == 8
}

pure library(name: Str, properties: List[gnu_note.Entry]) -> elfshared.Library {
  elfshared.Library(name: name, soname: null, needed: [], machine: request.Arm64, symbols: [], properties: properties)
}

test gcs_report_dynamic_names_libraries_missing_gcs {
  let a = unit("a.o", request.Arm64, [note([entry(ARM64_AND, 5)])])
  let missing = library("d.so", [])
  let marked = library("c.so", [gnu_note.Entry(key: ARM64_AND, value: 5)])
  let always = {...plain(), z_gcs: request.GcsAlways}
  let built = property.construct([a], request.Arm64, always, [missing])
  assert [found.message for found in built.diagnostics] == ["d.so: -z gcs-report-dynamic=warning: missing GNU_PROPERTY_AARCH64_FEATURE_1_GCS"]
  assert built.diagnostics[0].warning
  let quiet = property.construct([a], request.Arm64, always, [marked])
  assert quiet.diagnostics.is_empty()
  let error = property.construct([a], request.Arm64, {...plain(), z_gcs_report_dynamic: request.ReportError}, [missing])
  assert [found.message for found in error.diagnostics] == ["d.so: -z gcs-report-dynamic=error: missing GNU_PROPERTY_AARCH64_FEATURE_1_GCS"]
  assert !error.diagnostics[0].warning
  let x86 = property.construct([unit("a.o", request.Amd64, [])], request.Amd64, always, [missing])
  assert x86.diagnostics.is_empty()
}
