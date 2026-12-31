##! The link pipeline and the entry point for in-process callers.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object as contract
use src.contracts.plan
use src.contracts.request
use src.debug.compact as debug_compact
use src.debug.dwarf
use src.debug.index as debug_index
use src.debug.inputs as debug_inputs
use src.dynamic.versions as vtable
use src.emit.digest
use src.emit.endbr
use src.emit.image
use src.emit.late
use src.emit.relocatable
use src.emit.separate_debug
use src.emit.symbols as symtab
use src.io.entropy
use src.io.files
use src.io.host_paths
use src.io.inputs
use src.io.report
use src.io.repro
use src.io.rooting
use src.io.scripts
use src.io.timing
use src.io.version_files
use src.layout.arrange
use src.layout.placement
use src.layout.discard
use src.layout.initfini
use src.layout.merge
use src.layout.segments as segs
use src.linker.assemble
use src.linker.boundaries
use src.linker.defsym
use src.linker.dynamicout
use src.linker.ehframe
use src.linker.got
use src.linker.property
use src.linker.versioning
use src.linker.provides
use src.report.dependencies as report_dependencies
use src.report.diagnostics
use src.report.mapfile as report_map
use src.report.trace as report_trace
use src.resolve.comdat
use src.resolve.gc
use src.resolve.icf
use src.resolve.needed
use src.resolve.select as selection
use src.resolve.symbols
use src.resolve.unresolved
use src.reloc.tlscheck
use src.reloc.tlsrelax
use src.version.names as version_names

pure machine_for(wanted: request.Request, objects: List[contract.Object]) -> Result[request.Machine, failure.LinkError] {
  let first = objects[0].machine
  let machine = wanted.machine ?? first
  for unit in objects {
    if unit.machine != machine { return Err(failure.LinkError.Usage(message: f"{unit.name}: incompatible file type: built for another processor")) }
  }
  Ok(machine)
}

pure entry_address(wanted: request.Request, resolution: plan.Resolution, layout: plan.Layout) -> Result[Int, failure.LinkError] {
  match resolution.sites.get(wanted.entry) {
    Ok(site) => arrange.symbol_address(resolution, layout, site)
    Err(_) => Ok(0)
  }
}

# One option a stage cannot honor yet: whether the request asks for it, and how the command line spells it.
type Refusal = {asked: Bool, option: Str}

pure kind_option(kind: request.OutputKind) -> Str {
  match kind {
    request.Static => "-static"
    request.StaticPie => "-static -pie"
    request.Exec => "-no-pie"
    request.Pie => "-pie"
    request.Shared => "-shared"
    request.Relocatable => "-r"
  }
}

# Whether the request asks for dynamic output: PIE and shared always, and a non-PIE executable when it names a shared
# library, a linker script, the interpreter or a dynamic export. Everything else links statically.
pure dynamic_output_kind(wanted: request.Request) -> Bool {
  if wanted.output_kind is request.Pie or wanted.output_kind is request.Shared { return true }
  if wanted.output_kind != request.Exec { return false }
  if wanted.dynamic_linker != null or wanted.export_dynamic or !wanted.dynamic_list.is_empty() or wanted.dynamic_list_data { return true }
  for input in wanted.inputs {
    match input {
      request.Library(_) => { return true }
      request.Script(_) => { return true }
      else => ()
    }
  }
  false
}

## Refuses, by name, an option the request carries that no stage honors yet. An accepted option that does nothing is a defect.
## The unit that implements a field deletes its line.
export pure refuse_unimplemented(wanted: request.Request) -> Result[Unit, failure.LinkError] {
  let elsewhere = wanted.output_kind != request.Static
  let static_link = wanted.output_kind == request.Static
  let static_pie = wanted.output_kind == request.StaticPie
  # What only a dynamic output has: a static PIE has no dynamic symbols, so no hash table either.
  let dynamic = elsewhere and !static_pie
  let dynamic_output = dynamic_output_kind(wanted)
  let relocated = wanted.output_kind == request.Relocatable
  let refusals = [
    Refusal(asked: relocated and wanted.separate_debug_file != null, option: "-r with --separate-debug-file"),
    Refusal(asked: wanted.output_kind != request.Shared and wanted.soname != null, option: "--soname"),
    Refusal(asked: !dynamic_output and !wanted.rpaths.is_empty(), option: "--rpath"),
    Refusal(asked: !dynamic_output and !wanted.enable_new_dtags, option: "--disable-new-dtags"),
    Refusal(asked: (wanted.output_kind == request.Static or wanted.output_kind == request.Relocatable or static_pie) and wanted.dynamic_linker != null, option: "--dynamic-linker"),
    Refusal(asked: wanted.emit_relocs and wanted.strip == request.StripAll and !relocated, option: "--strip-all may not be used with --emit-relocs"),
    Refusal(asked: wanted.emit_relocs and wanted.separate_debug_file != null, option: "--emit-relocs with --separate-debug-file"),
    Refusal(asked: !dynamic_output and !wanted.exclude_libs.is_empty(), option: "--exclude-libs"),
    Refusal(asked: relocated and wanted.hash_style != null, option: "--hash-style"),
    Refusal(asked: relocated and wanted.z_now != null, option: "-z now"),
    Refusal(asked: relocated and wanted.z_relro != null, option: "-z relro"),
    Refusal(asked: !wanted.apply_dynamic_relocs, option: "--no-apply-dynamic-relocs"),
    Refusal(asked: wanted.spare_dynamic_tags != 5 and !static_pie, option: "--spare-dynamic-tags"),
    Refusal(asked: !wanted.z_delete, option: "-z nodelete"),
  ]
  for refusal in refusals {
    if refusal.asked { return Err(failure.unsupported(refusal.option)) }
  }
  Ok(())
}

# The output file's bytes, its debug file's bytes when `--separate-debug-file` asks for one, the lines `--print-gc-sections` reports, the groups `--print-icf-sections` reports, the warning lines a successful link reports, and the report lines the other options ask for.
type Built = {
  image: Bytes,
  removed: List[Str],
  groups: List[icf.Group],
  debug: Bytes? = null,
  warnings: List[Str] = [],
  trace_lines: List[Str] = [],
  unresolved_lines: List[Str] = [],
  dependency_lines: List[Str] = [],
  dependency_file_lines: List[Str] = [],
  map_lines: List[Str] = [],
  repro_files: List[repro.Capture] = [],
}

type Retained = {names: List[Str], data: Bytes}

pure relocatable_part(machine: request.Machine, part: linker.Part) -> contract.Object {
  let null_section = contract.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  contract.Object(name: "<linker>", machine: machine, sections: [null_section] + part.sections, symbols: contract.columns_of_symbols(part.symbols), first_global: 0, relocations: [contract.empty_relocations()] + [contract.columns_of_relocations(entries) for entries in part.relocations])
}

proc read_retained(path: Str) -> Result[Retained, failure.LinkError] {
  match host_paths.host(path).read_bytes() {
    Ok(data) => Ok(Retained(names: symtab.retained_names(data), data: data))
    Err(error) => Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {diagnostics.reason(error.message)}"))
  }
}

# Relocates every chunk and packs the runs. The relocated pieces are only needed by the pack, so they die with this
# proc's frame, before the tables and the image are built.
proc relocate_and_pack(resolution: plan.Resolution, layout: plan.Layout, wanted: request.Request, rules: symtab.Rules, observed: timing.Clock?) -> Result[image.Packed, failure.LinkError] {
  let relocated = image.relocate(resolution, layout, wanted.strip == request.StripAll, rules, wanted.emit_relocs)?
  timing.mark(observed, "relocate")
  let packed = image.pack_image(resolution, relocated, false, wanted.compress_debug_sections, wanted.oformat_binary)?
  timing.mark(observed, "pack")
  Ok(packed)
}

# The same objects without their relocation tables, for the stages after the last one that reads them.
pure without_relocations(objects: List[contract.Object]) -> List[contract.Object] {
  let empty = contract.empty_relocations()
  var cleared: List[contract.Object] = []
  for unit in objects { cleared += [{...unit, relocations: [empty for _ in unit.sections]}] }
  cleared
}

proc build_report(wanted: request.Request, captured: List[repro.Capture] = [], clock: timing.Clock? = null) -> Result[Built, failure.LinkError] {
  refuse_unimplemented(wanted)?
  let observed = if clock != null { clock } else { timing.start() }
  let sort_debug = match env.get("MOLD_DEBUG") {
    Ok(value) => !value.is_empty(),
    Err(_) => false,
  }
  var retained: List[Str]? = null
  var repro_files: List[repro.Capture] = captured
  if let path = wanted.retain_symbols_file {
    let kept = read_retained(path)?
    retained = kept.names
    repro_files += [repro.Capture(name: path, data: kept.data)]
  }
  var loaded = inputs.load_all(wanted)?
  repro_files += loaded.captures
  let version_sources = version_files.read(wanted, loaded.versions)?
  timing.mark(observed, "load")
  if loaded.sources.is_empty() and loaded.libraries.is_empty() { return Err(failure.LinkError.Usage(message: "no input files")) }
  # A script's symbol assignments are `--defsym` aliases after the command line's, as the donor appends them.
  let assigned = scripts.defsyms(loaded.assignments)
  var effective = if assigned.is_empty() { wanted } else { {...wanted, defsyms: wanted.defsyms + assigned} }
  if effective.output_kind == request.Exec and effective.dynamic_linker == null and loaded.libraries.is_empty() and !effective.export_dynamic and effective.dynamic_list.is_empty() and !effective.dynamic_list_data {
    effective = {...effective, output_kind: request.Static}
  }
  let defined_names = defsym.names(effective)
  let dynamic_output = effective.output_kind is request.Pie or effective.output_kind is request.Shared or effective.output_kind is request.Exec
  var referenced = defsym.references(effective) + effective.require_defined
  if dynamic_output {
    for name in versioning.library_references(loaded.libraries) {
      if name not in referenced { referenced += [name] }
    }
  }
  let library_claims = needed.claims(loaded.libraries)
  var selection_roots: List[Bool] = []
  var objects: List[contract.Object] = []
  var selected = selection.select_with_roots(loaded.sources, referenced, defined_names, effective.limits, wrap: effective.wrap, globs: effective.undefined_globs, library_claims: library_claims)?
  selection_roots = selected.roots
  objects = [version_names.normalize(unit) for unit in selected.objects]
  selected = selection.Selection(objects: [], roots: [])
  if objects.is_empty() and !(effective.output_kind == request.Shared and !loaded.libraries.is_empty()) {
    return Err(failure.LinkError.Usage(message: "no input files: no archive member is needed"))
  }
  let machine = if objects.is_empty() {
    let chosen = effective.machine ?? loaded.libraries[0].library.machine
    for input in loaded.libraries {
      if input.library.machine != chosen { return Err(failure.LinkError.Usage(message: f"{input.path}: incompatible file type: built for another processor")) }
    }
    chosen
  } else {
    machine_for(effective, objects)?
  }
  timing.mark(observed, "select")
  var trace_lines: List[Str] = []
  if effective.trace { trace_lines += report_trace.file_lines(loaded.sources, loaded.libraries)? }
  if !effective.trace_symbols.is_empty() {
    let rooted = [effective.entry] + defsym.references(effective) + effective.require_defined
    trace_lines += report_trace.symbol_lines(objects, selection_roots, effective.trace_symbols, rooted, loaded.libraries)
  }
  loaded = {...loaded, sources: [], captures: []}
  if effective.output_kind == request.Relocatable {
    var relocatable_objects = objects
    if effective.gdb_index { relocatable_objects = debug_inputs.scan(relocatable_objects)?.objects }
    if effective.strip != request.KeepAll { relocatable_objects = discard.strip_debug(relocatable_objects) }
    relocatable_objects = defsym.override(relocatable_objects, defined_names)
    let merged = merge.merge(relocatable_objects, null)?
    relocatable_objects = merged.objects
    let properties = property.construct(relocatable_objects, machine, effective, [input.library for input in loaded.libraries])
    relocatable_objects = properties.objects
    var relocatable_warnings: List[Str] = []
    var relocatable_errors: List[Str] = []
    for diagnostic in properties.diagnostics {
      if diagnostic.warning {
        if !effective.no_warnings {
          if effective.fatal_warnings { relocatable_errors += [diagnostic.message] } else { relocatable_warnings += [diagnostic.message] }
        }
      } else {
        relocatable_errors += [diagnostic.message]
      }
    }
    if !relocatable_errors.is_empty() { return Err(failure.LinkError.Report(lines: relocatable_errors)) }
    var with_parts = relocatable_objects
    if !merged.part.sections.is_empty() { with_parts += [relocatable_part(machine, merged.part)] }
    if !properties.part.sections.is_empty() { with_parts += [relocatable_part(machine, properties.part)] }
    if !effective.defsyms.is_empty() {
      let sites = symbols.resolve(with_parts, allow_multiple: true)?.sites
      let aliases = defsym.part(with_parts, sites, [], effective.defsyms, relocatable: true)?
      with_parts += [relocatable_part(machine, aliases)]
    }
    let prepared = placement.prepare(placement.settings_of(effective))?
    let random = if effective.build_id == request.Uuid { entropy.secure(16)? } else { b"" }
    timing.mark(observed, "prepass")
    let image = relocatable.combine(with_parts, machine, effective.limits, effective.compress_debug_sections, build_id: effective.build_id, package_metadata: effective.package_metadata, random: random, merge_sections: effective.relocatable_merge_sections, prepared: prepared)?
    timing.mark(observed, "emit")
    return Ok(Built(image: image, removed: [], groups: [], warnings: relocatable_warnings, trace_lines: trace_lines, repro_files: repro_files))
  }
  objects = defsym.override(comdat.deduplicate(objects), defined_names)
  let chosen_provides = provides.choose(loaded.provides, objects, effective)
  let execstack_needed = segs.needs_executable_stack(objects)
  var shaping = segs.for_request(effective, execstack_needed)
  if !effective.section_order.is_empty() and shaping.separate_code == request.PagesOverlap {
    shaping = {...shaping, separate_code: request.PagesSplitAll}
  }
  var warnings: List[Str] = []
  var errors: List[Str] = []
  for message in segs.execstack_warnings(effective, objects) {
    if effective.no_warnings { } else if effective.fatal_warnings { errors += [message] } else { warnings += [message] }
  }
  if effective.warn_common {
    for message in symbols.common_warnings(objects, demangle_enabled: effective.demangle) {
      if effective.no_warnings { } else if effective.fatal_warnings { errors += [message] } else { warnings += [message] }
    }
  }
  let repeated = symbols.duplicates(objects, demangle_enabled: effective.demangle)
  if !repeated.is_empty() and !effective.allow_multiple_definition {
    if effective.noinhibit_exec { warnings += repeated } else { return Err(failure.LinkError.Report(lines: repeated)) }
  }
  let multiple = effective.allow_multiple_definition or effective.noinhibit_exec
  if effective.strip != request.KeepAll { objects = discard.strip_debug(objects) }
  if effective.zero_to_bss { objects = discard.zero_to_bss(objects) }
  var debug_units: debug_inputs.Units? = null
  if effective.gdb_index {
    let scanned = debug_inputs.scan(objects)?
    objects = scanned.objects
    debug_units = debug_inputs.read_units(scanned.files)?
  }
  timing.mark(observed, "prepass")
  var removed: List[Str] = []
  var marked: Map[Bool]? = null
  if effective.gc_sections {
    var initial = symbols.resolve(objects, allow_multiple: multiple, demangle_enabled: effective.demangle)?
    var decided = versioning.apply(objects, initial.sites, loaded.libraries, effective, version_sources)?
    var exported: Map[Bool] = {}
    for {key: name, value: on} in decided.exported {
      if on { exported[name] = true }
    }
    var collected = gc.collect(initial, {...effective, undefined: defsym.references(effective)}, exported)?
    objects = collected.objects
    removed = if effective.print_gc_sections != null { collected.removed } else { [] }
    marked = collected.marked
    collected = gc.Collected(objects: [], removed: [])
    decided = versioning.nothing()
    exported = {}
    initial = plan.Resolution(objects: [], sites: {})
  }
  timing.mark(observed, "gc")
  var groups: List[icf.Group] = []
  if effective.icf != request.IcfOff {
    var applied: versioning.Applied? = null
    let icf_resolution = symbols.resolve(objects, allow_multiple: multiple)?
    if effective.output_kind is request.Pie or effective.output_kind is request.Shared or effective.output_kind is request.Exec {
      applied = versioning.apply(objects, icf_resolution.sites, loaded.libraries, effective, version_sources)?
    }
    var folded = icf.fold(objects, effective, icf_resolution, applied: applied)?
    objects = folded.objects
    groups = if effective.print_icf_sections != null { folded.groups } else { [] }
    folded = icf.Folded(objects: [], groups: [])
    applied = null
  }
  timing.mark(observed, "icf")
  var merged = merge.merge(objects, merge.COMMENT_VERSION, sort_debug)?
  var framed = ehframe.construct(merged.objects, machine, effective.eh_frame_hdr ?? true)?
  var properties = property.construct(framed.objects, machine, effective, [input.library for input in loaded.libraries])
  objects = properties.objects
  for diagnostic in properties.diagnostics {
    if diagnostic.warning {
      if !effective.no_warnings {
        if effective.fatal_warnings { errors += [diagnostic.message] } else { warnings += [diagnostic.message] }
      }
    } else {
      errors += [diagnostic.message]
    }
  }
  if !errors.is_empty() { return Err(failure.LinkError.Report(lines: errors)) }
  objects = initfini.convert_legacy(objects)?
  placement.validate_sections(objects, machine, effective.discard_sections)?
  objects = boundaries.overridden(objects, effective.physical_image_base != null, effective.start_stop)
  timing.mark(observed, "merge")
  var kept_libraries: List[inputs.DynamicInput] = []
  var imports: Map[Bool] = {}
  var plt_bti = false
  var plt_endbr: Map[Bool] = {}
  var resolution: plan.Resolution = plan.Resolution(objects: [], sites: {})
  var resolved_input = symbols.resolve(objects, allow_multiple: multiple, demangle_enabled: effective.demangle)?
  var object_sites = resolved_input.sites
  resolved_input = plan.Resolution(objects: [], sites: {})
  var import_index: versioning.ImportIndex? = null
  if !loaded.libraries.is_empty() { import_index = versioning.import_index(loaded.libraries, objects) }
  kept_libraries = needed.select_needed(objects, object_sites, loaded.libraries, marked, import_index)
  if dynamic_output { imports = dynamicout.external_names(objects, kept_libraries, effective.output_kind, dynamicout.promotes_weak(effective, effective.output_kind), marked) }
  var seen_shlibs: Map[Bool] = {}
  var shlibs: List[unresolved.ShlibFile] = []
  for input in loaded.libraries {
    let soname = versioning.library_name(input)
    if soname in seen_shlibs { continue }
    seen_shlibs[soname] = true
    var entries: List[unresolved.ShlibSymbol] = []
    for item in input.library.symbols {
      entries += [unresolved.ShlibSymbol(name: item.name, version: item.version, default_version: item.default_version, undefined: item.undefined, bind: item.bind, visibility: item.visibility)]
    }
    shlibs += [unresolved.ShlibFile(name: input.path, soname: soname, needed: input.library.needed, symbols: entries)]
  }
  let shlib_errors = unresolved.shlib_undefined(objects, object_sites, shlibs, effective)
  if !shlib_errors.is_empty() {
    if effective.noinhibit_exec {
      warnings += shlib_errors
    } else {
      return Err(failure.LinkError.Report(lines: shlib_errors))
    }
  }
  var type_foreign: List[symbols.ForeignFile] = []
  for input in kept_libraries {
    type_foreign += [symbols.ForeignFile(name: input.path, symbols: [symbols.ForeignSymbol(name: item.name, kind: item.kind) for item in input.library.symbols])]
  }
  let type_warnings = symbols.type_mismatches(objects, type_foreign, object_sites, demangle_enabled: effective.demangle)
  if !type_warnings.is_empty() {
    if effective.no_warnings {
      ()
    } else if effective.fatal_warnings {
      return Err(failure.LinkError.Report(lines: type_warnings))
    } else {
      warnings += type_warnings
    }
  }
  shlibs = []
  type_foreign = []
  seen_shlibs = {}
  objects = tlsrelax.relax(objects, object_sites, imports, machine, effective.output_kind, effective.relax, effective.z_dlopen)
  objects = symbols.merge_visibility(objects)
  var no_objects: List[contract.Object] = []
  var foreign: Map[Bool] = {}
  if dynamic_output { foreign = dynamicout.external_names(no_objects, kept_libraries, effective.output_kind) }
  let discarded = unresolved.discarded_comdat(objects, object_sites, foreign, effective)
  if !discarded.is_empty() { return Err(failure.LinkError.Report(lines: discarded)) }
  var applied = versioning.apply(objects, object_sites, loaded.libraries, effective, version_sources)?
  if !applied.warnings.is_empty() {
    if effective.no_warnings {
      ()
    } else if effective.fatal_warnings {
      return Err(failure.LinkError.Report(lines: applied.warnings))
    } else {
      warnings += applied.warnings
    }
  }
  timing.mark(observed, "resolve")
  let provided = provides.part(chosen_provides)
  let dynamic_slots = got.slots(objects, machine, dynamic_output, got.relaxes_tlsld(machine, effective.output_kind, effective.relax))
  plt_bti = machine is request.Arm64 and property.arm64_bti(properties.entries)
  if dynamic_output {
    var provided_map: Map[contract.Symbol] = {}
    for symbol in provided.symbols { provided_map[symbol.name] = symbol }
    let cie = dynamicout.cie_imports(framed.part.sections, contract.columns_of_symbols(framed.part.symbols), [contract.columns_of_relocations(entries) for entries in framed.part.relocations], objects, object_sites, provided_map, imports, kept_libraries, effective.output_kind)?
    for name in cie.keys { plt_endbr[name] = true }
  }
  let linker_object = assemble.linker_object(objects, object_sites, machine, merged.part, framed.part, properties.part, effective, kept_libraries, dynamic_slots, applied, provided, plt_bti, effective.z_pac_plt, marked, import_index)?
  var resolved = symbols.resolve(objects + [linker_object], allow_multiple: multiple, imports: imports, demangle_enabled: effective.demangle)?
  timing.mark(observed, "dynamic")
  tlscheck.validate(objects, resolved.sites, imports, machine, effective.output_kind)?
  timing.mark(observed, "resolve2")
  let missing = unresolved.policy(effective)
  let required = unresolved.require_defined(resolved.sites, effective)
  if !required.errors.is_empty() { return Err(failure.LinkError.Report(lines: required.errors)) }
  warnings += required.warnings
  let undefined = unresolved.references(resolved, effective, missing, foreign)
  if !undefined.errors.is_empty() { return Err(failure.LinkError.Report(lines: undefined.errors)) }
  warnings += undefined.warnings
  let tolerate = !(missing is unresolved.MissingError) or effective.noinhibit_exec
  var plt_sites: Map[plan.Site] = {}
  let linker_index = resolved.objects.len() - 1
  let linker_unit = resolved.objects[linker_index]
  let linker_table = linker_unit.symbols
  for index in range(linker_unit.first_global, contract.symbol_count(linker_table)) {
    let section = contract.symbol_in_section(linker_table, index)
    if section != null and (section ?? 0) < linker_unit.sections.len() and linker_unit.sections[section ?? 0].name == ".plt" {
      plt_sites[linker_table.names[index]] = plan.Site(object: linker_index, symbol: index)
    }
  }
  resolution = {...resolved, slots: dynamic_slots, imports: imports, plt: plt_sites, output_kind: effective.output_kind, allow_undefined: tolerate, localized: applied.localized, relax: effective.relax}
  object_sites = {}
  import_index = null
  applied = versioning.nothing()
  resolved = plan.Resolution(objects: [], sites: {})
  merged = merge.Merged(objects: [], part: linker.Part(sections: [], symbols: [], relocations: []))
  framed = ehframe.Built(objects: [], part: linker.Part(sections: [], symbols: [], relocations: []))
  properties = property.Built(objects: [], part: linker.Part(sections: [], symbols: [], relocations: []), diagnostics: [])
  let bind_now = effective.z_now ?? false
  let warn_textrel = effective.warn_textrel or (effective.output_kind == request.Shared and effective.warn_shared_textrel)
  if warn_textrel and !effective.z_text {
    let textrel_lines = dynamicout.textrel_warnings(objects, machine, effective.output_kind)
    if !textrel_lines.is_empty() {
      warnings += textrel_lines
      warnings += ["creating a DT_TEXTREL in an output file"]
    }
  }
  var settings = placement.settings_of(effective)
  if settings.shuffle is request.ShuffledRandomly {
    let drawn = entropy.secure(8)?
    let seed = bytes.read_le(drawn, 8, 0) ?? 0
    settings = {...settings, shuffle: request.ShuffledSeed(seed)}
  }
  let policy = segs.policy(machine, shaping)?
  if let segment = effective.ttext_segment {
    if segment % policy.page != 0 { warnings += [f"-Ttext-segment is not a multiple of page size: {segment}"] }
  }
  let oversized = arrange.dynsym_over_limit(resolution, machine, effective.output_kind, bind_now, shaping, settings, sort_debug)?
  if oversized != null {
    let chunks = oversized ?? 0
    let stripped = effective.strip == request.StripAll
    let base = 1 + chunks + (if stripped { 0 } else { 3 }) + (if effective.gdb_index { 1 } else { 0 })
    let count = if !effective.z_sectionheader { 0 } else { base + (if !stripped and base >= abi.SHN_LORESERVE { 1 } else { 0 }) }
    return Err(failure.LinkError.Report(lines: [f"{effective.output}: .dynsym: too many output sections: {count} requested, but ELF allows at most 65279"]))
  }
  var layout = arrange.arrange(resolution, machine, effective.limits, effective.output_kind, bind_now, shaping, settings, sort_debug)?
  layout = {...layout, plt_bti: plt_bti, plt_pac: effective.z_pac_plt, plt_endbr: plt_endbr}
  timing.mark(observed, "layout")
  if segs.has_rwx(layout.segments) {
    let warn_rwx = effective.warn_rwx_segments ?? true
    let message = f"{effective.output} has a LOAD segment with RWX permissions"
    if warn_rwx {
      if effective.error_rwx_segments {
        if effective.noinhibit_exec { warnings += [message] } else { return Err(failure.LinkError.Report(lines: [message])) }
      } else if !effective.no_warnings {
        if effective.fatal_warnings { return Err(failure.LinkError.Report(lines: [message])) } else { warnings += [message] }
      }
    }
  }
  let provided_result = provides.apply(resolution.objects, objects.len(), layout, chosen_provides, effective.noinhibit_exec)?
  resolution = {...resolution, objects: provided_result.objects}
  warnings += provided_result.warnings
  var debug_moved: List[debug_index.Moved] = []
  if effective.compact_debug and !effective.oformat_binary and effective.z_sectionheader and !layout.ordered and !effective.emit_relocs {
    let compacted = debug_compact.compact(resolution, layout)?
    if compacted.changed {
      layout = compacted.layout
      debug_moved = compacted.moved
    }
  }
  var gdb_index_bytes: Bytes? = null
  if effective.gdb_index {
    let units = debug_units ?? debug_inputs.Units(cus: [], tus: [], has_info: false)
    let index = debug_index.prepare_index(units)?
    let sections = dwarf.RangeSections(
      info: image.section_bytes(resolution, layout, ".debug_info")?,
      abbrev: image.section_bytes(resolution, layout, ".debug_abbrev")?,
      ranges: image.section_bytes(resolution, layout, ".debug_ranges")?,
      addr: image.section_bytes(resolution, layout, ".debug_addr")?,
      rnglists: image.section_bytes(resolution, layout, ".debug_rnglists")?,
    )
    gdb_index_bytes = debug_index.write_index(index, layout.positions, sections, debug_moved)?
  }
  let pie_kind = effective.output_kind is request.Pie or effective.output_kind is request.Shared or effective.output_kind is request.StaticPie
  # -Ttext-segment makes a PIE or static PIE a fixed-address ET_EXEC while keeping its PIE dynamic flags.
  let pie = pie_kind and !(effective.ttext_segment != null and (effective.output_kind is request.Pie or effective.output_kind is request.StaticPie))
  let absent_entry = effective.entry not in resolution.sites
  if absent_entry and !(effective.output_kind == request.Shared and effective.entry == "_start") and !effective.no_warnings {
    warnings += [f"entry symbol is not defined: {effective.entry}"]
  }
  let entry = if absent_entry { 0 } else { entry_address(effective, resolution, layout)? }
  let random = if effective.build_id == request.Uuid { entropy.secure(16)? } else { b"" }
  var import_names: Map[Str] = {}
  if dynamic_output {
    let kept_index = versioning.import_index(kept_libraries, objects)
    for unit in objects {
      let table = unit.symbols
      for index in range(unit.first_global, contract.symbol_count(table)) {
        if !contract.symbol_undefined(table, index) { continue }
        let key = version_names.symbol_key_at(table, index)
        if key not in imports or key in import_names { continue }
        let target = versioning.resolve_import_indexed(kept_index, version_names.raw_at(table, index))
        if target.library != null {
          let shown = match target.binding {
            vtable.Needed(_, version, _) => f"{target.name}@{version}"
            else => target.name
          }
          import_names[key] = shown
        }
      }
    }
  }
  if late.dynsym_over_limit(resolution, layout)? {
    let stripped = effective.strip == request.StripAll
    let base = 1 + layout.chunks.len() + (if stripped { 0 } else { 3 }) + (if gdb_index_bytes == null { 0 } else { 1 })
    let count = if !effective.z_sectionheader { 0 } else { base + (if !stripped and base >= abi.SHN_LORESERVE { 1 } else { 0 }) }
    return Err(failure.LinkError.Report(lines: [f"{effective.output}: .dynsym: too many output sections: {count} requested, but ELF allows at most 65279"]))
  }
  let rules = symtab.Rules(discard_all: effective.discard_all, discard_locals: effective.discard_locals, retained: retained, headers: effective.z_sectionheader, import_names: import_names, marked: marked)
  let debug_path = separate_debug.path_of(effective.output, effective.separate_debug_file)
  let map_lines = if effective.map != null { report_map.lines(resolution, layout, effective.strip == request.StripAll or effective.oformat_binary, rules, effective.oformat_binary)? } else { [] }
  let unresolved_lines = if !effective.trace_symbols.is_empty() { report_trace.unresolved_lines(resolution, effective.trace_symbols) } else { [] }
  let dependency_lines = if effective.print_dependencies { report_dependencies.lines(resolution, kept_libraries) } else { [] }
  let dependency_file_lines = if effective.dependency_file != null { report_dependencies.dependency_file(effective.output, loaded.opened) } else { [] }
  if debug_path != null {
    let split = separate_debug.split(resolution, layout, machine, entry, effective.build_id, random, pie, effective.strip == request.StripAll, debug_path ?? "", effective.compress_debug_sections, rules, gdb_index_bytes)?
    timing.mark(observed, "emit")
    timing.mark(observed, "stamp")
    return Ok(Built(image: split.main, removed: removed, groups: groups, debug: split.debug, warnings: warnings, trace_lines: trace_lines, unresolved_lines: unresolved_lines, dependency_lines: dependency_lines, dependency_file_lines: dependency_file_lines, map_lines: map_lines, repro_files: repro_files))
  }
  var built = b""
  let packed = relocate_and_pack(resolution, layout, effective, rules, observed)?
  # Relocation tables are dead once every chunk is relocated, unless --z-rewrite-endbr still reads them;
  # they are the largest emit-era records, so drop them before the tables and the image are built.
  if !effective.z_rewrite_endbr {
    let cleared = without_relocations(resolution.objects)
    objects = cleared
    resolution = {...resolution, objects: cleared}
  }
  built = image.serialize(resolution, packed, machine, entry, effective.strip == request.StripAll, pie, false, rules, gdb_index_bytes)?
  if effective.z_rewrite_endbr {
    built = endbr.rewrite(resolution, layout, machine, effective, built)?
    let cleared = without_relocations(resolution.objects)
    objects = cleared
    resolution = {...resolution, objects: cleared}
  }
  timing.mark(observed, "emit")
  let stamp = digest.stamp_placement(effective.build_id, resolution, layout, built, random)?
  if stamp.at >= 0 { built = bytes.with_bytes(built, stamp.at, stamp.patch) ?? built }
  timing.mark(observed, "stamp")
  Ok(Built(image: built, removed: removed, groups: groups, warnings: warnings, trace_lines: trace_lines, unresolved_lines: unresolved_lines, dependency_lines: dependency_lines, dependency_file_lines: dependency_file_lines, map_lines: map_lines, repro_files: repro_files))
}

## Links in memory and returns the output file's bytes. The same request and input contents give the same bytes.
export proc build(wanted: request.Request) -> Result[Bytes, failure.LinkError] {
  Ok(build_report(wanted, [])?.image)
}

# Resolves the files the donor reads before `-C` changes the directory: --retain-symbols-file and dynamic lists.
pure resolve_pre(wanted: request.Request, cwd: Path) -> request.Request {
  let chroot = wanted.chroot ?? ""
  var r = wanted
  if let path = wanted.retain_symbols_file { r.retain_symbols_file = rooting.pre_chdir(chroot, cwd, path) }
  if !wanted.dynamic_list.is_empty() {
    var lists: List[request.DynamicList] = []
    for source in wanted.dynamic_list {
      match source {
        request.DynamicFile(path) => lists += [request.DynamicFile(rooting.pre_chdir(chroot, cwd, path))]
        request.DynamicPattern(pattern) => lists += [request.DynamicPattern(pattern)]
      }
    }
    r.dynamic_list = lists
  }
  r
}

proc link_here(wanted: request.Request, command_line: List[Str], captured: List[repro.Capture]) -> Result[Unit, failure.LinkError] {
  let chroot = wanted.chroot ?? ""
  let clock = timing.start()
  let mode = if wanted.output_kind == request.Relocatable { 0o644 } else { 0o755 }
  let built = build_report(wanted, captured, clock)?
  if wanted.repro {
    repro.write_archive(wanted.output, chroot, command_line, built.repro_files)?
  }
  for message in built.warnings { eprint diagnostics.warning(wanted.color_diagnostics, message) }
  if !built.trace_lines.is_empty() { report.publish_text(request.ToStdout, built.trace_lines.join("\n"))? }
  if wanted.gc_sections {
    if let target = wanted.print_gc_sections { report.gc_sections(target, built.removed)? }
  }
  if wanted.icf != request.IcfOff {
    if let target = wanted.print_icf_sections { report.icf_sections(target, built.groups)? }
  }
  if !built.unresolved_lines.is_empty() { report.publish_text(request.ToStdout, built.unresolved_lines.join("\n"))? }
  if !built.dependency_lines.is_empty() { report.publish_text(request.ToStdout, built.dependency_lines.join("\n"))? }
  let output = rooting.under(chroot, wanted.output)
  let debug_path = separate_debug.path_of(wanted.output, wanted.separate_debug_file)
  if debug_path != null {
    let debug_host = rooting.under(chroot, debug_path ?? "")
    files.publish_pair(output, built.image, mode, debug_host, built.debug ?? b"", 0o644)
  } else {
    files.publish(output, built.image, mode)
  }
  if let target = wanted.dependency_file {
    report.publish_text(target, built.dependency_file_lines.join("\n"), option: "--dependency-file")?
  }
  if wanted.map != null {
    let target = wanted.map
    report.publish_text(target, built.map_lines.join("\n"), option: "--print-map")?
  }
  timing.mark(clock, "publish")
  Ok(())
}

## Links and publishes the output. On failure the output path is untouched.
export proc link(wanted: request.Request, command_line: List[Str] = [], captured: List[repro.Capture] = []) -> Result[Unit, failure.LinkError] {
  let cwd = match fs.cwd() {
    Ok(path) => path
    Err(error) => { return Err(failure.LinkError.Io(path: "", message: f"cannot get current directory: {diagnostics.reason(error.message)}")) }
  }
  let prepared = resolve_pre(wanted, cwd)
  let dir = prepared.directory ?? ""
  if dir.is_empty() { return link_here(prepared, command_line, captured) }
  match cd (host_paths.host(dir)) { link_here(prepared, command_line, captured) } {
    Ok(inner) => inner
    Err(error) => Err(failure.LinkError.Io(path: dir, message: f"chdir failed: {dir}: {diagnostics.reason(error.message)}"))
  }
}
