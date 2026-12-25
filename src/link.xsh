##! The link pipeline and the entry point for in-process callers.

use src.contracts.failure
use src.contracts.object as contract
use src.contracts.plan
use src.contracts.request
use src.debug.dwarf
use src.debug.index as debug_index
use src.debug.inputs as debug_inputs
use src.emit.digest
use src.emit.image
use src.emit.relocatable
use src.emit.separate_debug
use src.emit.symbols as symtab
use src.io.entropy
use src.io.files
use src.io.inputs
use src.io.report
use src.io.scripts
use src.layout.arrange
use src.layout.discard
use src.layout.merge
use src.linker.assemble
use src.linker.defsym
use src.linker.dynamicout
use src.linker.ehframe
use src.linker.got
use src.linker.property
use src.linker.versioning
use src.report.dependencies as report_dependencies
use src.report.mapfile as report_map
use src.report.trace as report_trace
use src.resolve.comdat
use src.resolve.gc
use src.resolve.icf
use src.resolve.select as selection
use src.resolve.symbols
use src.resolve.unresolved
use src.version.assign
use src.version.names as version_names
use src.version.versions as version_parser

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
    Err(_) => Err(failure.LinkError.Undefined(symbol: wanted.entry, input: "", message: f"undefined symbol: {wanted.entry}: the entry point"))
  }
}

# One option a stage cannot honor yet: whether the request asks for it, and how the command line spells it.
type Refusal = {asked: Bool, option: Str}

pure kind_option(kind: request.OutputKind) -> Str {
  match kind {
    request.Static => "-static"
    request.StaticPie => "-static -pie"
    request.Pie => "-pie"
    request.Shared => "-shared"
    request.Relocatable => "-r"
  }
}

## Refuses, by name, an option the request carries that no stage honors yet. An accepted option that does nothing is a defect.
## The unit that implements a field deletes its line.
export pure refuse_unimplemented(wanted: request.Request) -> Result[Unit, failure.LinkError] {
  let elsewhere = wanted.output_kind != request.Static
  let static_link = wanted.output_kind == request.Static
  let static_pie = wanted.output_kind == request.StaticPie
  # What only a dynamic output has: a static PIE has no dynamic symbols, so no hash table either.
  let dynamic = elsewhere and !static_pie
  let dynamic_output = wanted.output_kind is request.Pie or wanted.output_kind is request.Shared
  let relocated = wanted.output_kind == request.Relocatable
  let refusals = [
    Refusal(asked: relocated and wanted.build_id != request.NoId, option: "-r with --build-id"),
    Refusal(asked: relocated and wanted.separate_debug_file != null, option: "-r with --separate-debug-file"),
    Refusal(asked: wanted.output_kind != request.Shared and wanted.soname != null, option: "--soname"),
    Refusal(asked: !dynamic_output and !wanted.rpaths.is_empty(), option: "--rpath"),
    Refusal(asked: !dynamic_output and !wanted.enable_new_dtags, option: "--disable-new-dtags"),
    Refusal(asked: (wanted.output_kind == request.Static or wanted.output_kind == request.Relocatable or static_pie) and wanted.dynamic_linker != null, option: "--dynamic-linker"),
    Refusal(asked: wanted.emit_relocs and wanted.strip == request.StripAll and !relocated, option: "--strip-all may not be used with --emit-relocs"),
    Refusal(asked: wanted.emit_relocs and wanted.separate_debug_file != null, option: "--emit-relocs with --separate-debug-file"),
    Refusal(asked: wanted.relocatable_merge_sections, option: "--relocatable-merge-sections"),
    Refusal(asked: !wanted.unique_globs.is_empty(), option: "--unique"),
    Refusal(asked: wanted.allow_shlib_undefined != null, option: "--allow-shlib-undefined"),
    Refusal(asked: wanted.error_rwx_segments, option: "--error-rwx-segments"),
    Refusal(asked: wanted.export_dynamic and !dynamic_output, option: "--export-dynamic"),
    Refusal(asked: dynamic and wanted.bsymbolic != request.BindNone, option: "-Bsymbolic"),
    Refusal(asked: !dynamic_output and !wanted.version_scripts.is_empty(), option: "--version-script"),
    Refusal(asked: !dynamic_output and !wanted.dynamic_list.is_empty(), option: "--dynamic-list"),
    Refusal(asked: !dynamic_output and wanted.dynamic_list_data, option: "--dynamic-list-data"),
    Refusal(asked: !dynamic_output and !wanted.exclude_libs.is_empty(), option: "--exclude-libs"),
    Refusal(asked: !wanted.filters.is_empty(), option: "--filter"),
    Refusal(asked: !wanted.auxiliaries.is_empty(), option: "--auxiliary"),
    Refusal(asked: !wanted.audit.is_empty(), option: "--audit"),
    Refusal(asked: !wanted.depaudit.is_empty(), option: "--depaudit"),
    Refusal(asked: wanted.default_symver and !dynamic_output, option: "--default-symver"),
    Refusal(asked: relocated and wanted.hash_style != null, option: "--hash-style"),
    Refusal(asked: relocated and wanted.z_now != null, option: "-z now"),
    Refusal(asked: dynamic_output and wanted.z_relro == false, option: "-z norelro"),
    Refusal(asked: static_pie and wanted.z_relro == false, option: "-z norelro"),
    Refusal(asked: relocated and wanted.z_relro != null, option: "-z relro"),
    Refusal(asked: !wanted.apply_dynamic_relocs, option: "--no-apply-dynamic-relocs"),
    Refusal(asked: wanted.pack_dyn_relocs != request.PackNone, option: "--pack-dyn-relocs"),
    Refusal(asked: wanted.use_android_relr_tags, option: "--use-android-relr-tags"),
    Refusal(asked: wanted.undefined_version, option: "--undefined-version"),
    Refusal(asked: wanted.package_metadata != null, option: "--package-metadata"),
    Refusal(asked: wanted.image_base != null, option: "--image-base"),
    Refusal(asked: wanted.physical_image_base != null, option: "--physical-image-base"),
    Refusal(asked: wanted.ttext_segment != null, option: "--Ttext-segment"),
    Refusal(asked: !wanted.section_start.is_empty(), option: "--section-start"),
    Refusal(asked: !wanted.section_align.is_empty(), option: "--section-align"),
    Refusal(asked: !wanted.section_order.is_empty(), option: "--section-order"),
    Refusal(asked: !wanted.discard_sections.is_empty(), option: "--discard-section"),
    Refusal(asked: wanted.filler != null, option: "--filler"),
    Refusal(asked: wanted.spare_dynamic_tags != 5 and !static_pie, option: "--spare-dynamic-tags"),
    Refusal(asked: wanted.spare_program_headers != 0, option: "--spare-program-headers"),
    Refusal(asked: wanted.omagic, option: "--omagic"),
    Refusal(asked: wanted.nmagic, option: "--nmagic"),
    Refusal(asked: wanted.oformat_binary, option: "--oformat=binary"),
    Refusal(asked: !wanted.rosegment, option: "--no-rosegment"),
    Refusal(asked: wanted.execute_only, option: "--execute-only"),
    Refusal(asked: wanted.compact_debug, option: "--compact-debug"),
    Refusal(asked: wanted.shuffle_sections != request.InOrder, option: "--shuffle-sections"),
    Refusal(asked: wanted.repro, option: "--repro"),
    Refusal(asked: wanted.start_stop, option: "--start-stop"),
    Refusal(asked: wanted.directory != null, option: "-C"),
    Refusal(asked: wanted.chroot != null, option: "--chroot"),
    Refusal(asked: wanted.z_execstack, option: "-z execstack"),
    Refusal(asked: wanted.z_execstack_if_needed, option: "-z execstack-if-needed"),
    Refusal(asked: wanted.z_origin, option: "-z origin"),
    Refusal(asked: wanted.z_nodefaultlib, option: "-z nodefaultlib"),
    Refusal(asked: wanted.z_global, option: "-z global"),
    Refusal(asked: wanted.z_initfirst, option: "-z initfirst"),
    Refusal(asked: wanted.z_interpose, option: "-z interpose"),
    Refusal(asked: !wanted.z_delete, option: "-z nodelete"),
    Refusal(asked: !wanted.z_dlopen, option: "-z nodlopen"),
    Refusal(asked: !wanted.z_dump, option: "-z nodump"),
    Refusal(asked: !wanted.z_copyreloc, option: "-z nocopyreloc"),
    Refusal(asked: wanted.z_keep_text_section_prefix, option: "-z keep-text-section-prefix"),
    Refusal(asked: wanted.z_max_page_size != null, option: "-z max-page-size"),
    Refusal(asked: wanted.z_separate_code != request.PagesOverlap, option: "-z separate-code"),
    Refusal(asked: wanted.z_stack_size != 0, option: "-z stack-size"),
    Refusal(asked: wanted.z_start_stop_visibility_protected, option: "-z start-stop-visibility=protected"),
    Refusal(asked: wanted.z_rodynamic, option: "-z rodynamic"),
    Refusal(asked: wanted.z_rewrite_endbr, option: "-z rewrite-endbr"),
    Refusal(asked: wanted.z_dynamic_undefined_weak != null, option: "-z dynamic-undefined-weak"),
    Refusal(asked: !static_link and wanted.z_ibt, option: "-z ibt"),
    Refusal(asked: !static_link and wanted.z_shstk, option: "-z shstk"),
    Refusal(asked: !static_link and wanted.z_force_bti, option: "-z force-bti"),
    Refusal(asked: !static_link and wanted.z_pac_plt, option: "-z pac-plt"),
    Refusal(asked: !static_link and wanted.z_gcs != request.GcsImplicit, option: "-z gcs"),
    Refusal(asked: !static_link and wanted.z_cet_report != request.ReportNone, option: "-z cet-report"),
    Refusal(asked: !static_link and (wanted.z_bti_report ?? request.ReportNone) != request.ReportNone, option: "-z bti-report"),
    Refusal(asked: !static_link and (wanted.z_gcs_report ?? request.ReportNone) != request.ReportNone, option: "-z gcs-report"),
    Refusal(asked: (wanted.z_gcs_report_dynamic ?? request.ReportNone) != request.ReportNone, option: "-z gcs-report-dynamic"),
    Refusal(asked: !static_link and wanted.z_x86_64_isa_level != 0, option: "-z x86-64-v"),
  ]
  for refusal in refusals {
    if refusal.asked { return Err(failure.unsupported(refusal.option)) }
  }
  Ok(())
}

proc read_versions(wanted: request.Request, loaded: inputs.Loaded) -> Result[versioning.Config, failure.LinkError] {
  var scripts: List[assign.Script] = []
  for path in wanted.version_scripts {
    match fp"{path}".read_bytes() {
      Ok(data) => {
        let text = data.utf8() ?? data.decode_lossy()
        scripts += [assign.Script(source: path, versions: version_parser.parse(path, text)?)]
      }
      Err(error) => return Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {error.message}"))
    }
  }
  for block in loaded.versions {
    scripts += [assign.Script(source: block.script, versions: version_parser.parse(block.script, block.text)?)]
  }
  var lists: List[assign.Listing] = []
  var seq = 0
  for item in wanted.dynamic_list {
    match item {
      request.DynamicPattern(text) => {
        lists += [assign.Listing(source: "--export-dynamic-symbol", patterns: [version_parser.Pattern(text: text, cpp: false, seq: seq)])]
      }
      request.DynamicFile(path) => {
        match fp"{path}".read_bytes() {
          Ok(data) => {
            let text = data.utf8() ?? data.decode_lossy()
            lists += [assign.Listing(source: path, patterns: version_parser.parse_dynamic_list(path, text)?)]
          }
          Err(error) => return Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {error.message}"))
        }
      }
    }
    seq += 1
  }
  Ok(versioning.Config(scripts: scripts, lists: lists))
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
}

proc read_retained(path: Str) -> Result[List[Str], failure.LinkError] {
  match fp"{path}".read_bytes() {
    Ok(data) => Ok(symtab.retained_names(data))
    Err(error) => Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {error.message}"))
  }
}

proc build_report(wanted: request.Request) -> Result[Built, failure.LinkError] {
  refuse_unimplemented(wanted)?
  var retained: List[Str]? = null
  if let path = wanted.retain_symbols_file { retained = read_retained(path)? }
  let loaded = inputs.load_all(wanted)?
  inputs.refuse_unapplied(loaded)?
  let sources = loaded.sources
  if sources.is_empty() { return Err(failure.LinkError.Usage(message: "no input files")) }
  # A script's symbol assignments are `--defsym` aliases after the command line's, as the donor appends them.
  let assigned = scripts.defsyms(loaded.assignments)
  let effective = if assigned.is_empty() { wanted } else { {...wanted, defsyms: wanted.defsyms + assigned} }
  let defined_names = defsym.names(effective)
  let dynamic_output = effective.output_kind is request.Pie or effective.output_kind is request.Shared
  var version_config = versioning.Config()
  if dynamic_output { version_config = read_versions(effective, loaded)? }
  var referenced = defsym.references(effective) + effective.require_defined
  if dynamic_output {
    for input in loaded.libraries {
      for symbol in input.library.symbols {
        if !symbol.undefined { continue }
        let key = if symbol.version == "" { symbol.name } else { symbol.name + "@" + symbol.version }
        if key not in referenced { referenced += [key] }
      }
    }
  }
  let selected = selection.select_with_roots(sources, referenced, defined_names, effective.limits, wrap: effective.wrap, globs: effective.undefined_globs)?
  var objects = [version_names.normalize(unit) for unit in selected.objects]
  if objects.is_empty() { return Err(failure.LinkError.Usage(message: "no input files: no archive member is needed")) }
  let machine = machine_for(effective, objects)?
  var trace_lines: List[Str] = []
  if effective.trace { trace_lines += report_trace.file_lines(sources)? }
  if !effective.trace_symbols.is_empty() {
    let rooted = [effective.entry] + defsym.references(effective) + effective.require_defined
    trace_lines += report_trace.symbol_lines(objects, selected.roots, effective.trace_symbols, rooted)
  }
  if effective.output_kind == request.Relocatable {
    var relocatable_objects = objects
    if effective.gdb_index { relocatable_objects = debug_inputs.scan(objects)?.objects }
    if effective.strip != request.KeepAll { relocatable_objects = discard.strip_debug(relocatable_objects) }
    return Ok(Built(image: relocatable.combine(relocatable_objects, machine, effective.limits, effective.compress_debug_sections)?, removed: [], groups: [], trace_lines: trace_lines))
  }
  var imports: Map[Bool] = {}
  if dynamic_output { imports = dynamicout.external_names(objects, loaded.libraries, effective.output_kind) }
  objects = defsym.override(comdat.deduplicate(objects), defined_names)
  var warnings: List[Str] = []
  let repeated = symbols.duplicates(objects)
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
  var removed: List[Str] = []
  if effective.gc_sections {
    let collected = gc.collect(symbols.resolve(objects, allow_multiple: multiple, imports: imports)?, {...effective, undefined: defsym.references(effective)})?
    objects = collected.objects
    removed = collected.removed
  }
  var groups: List[icf.Group] = []
  if effective.icf != request.IcfOff {
    let folded = icf.fold(objects, effective)?
    objects = folded.objects
    groups = folded.groups
  }
  let merged = merge.merge(objects, merge.COMMENT_VERSION)?
  let framed = ehframe.construct(merged.objects, machine, effective.eh_frame_hdr ?? true)?
  let properties = property.construct(framed.objects, machine, effective)
  objects = properties.objects
  var errors: List[Str] = []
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
  let defined = symbols.resolve(objects, allow_multiple: multiple, imports: imports)?
  let dynamic_slots = got.slots(objects, machine, dynamic_output)
  let linker_object = assemble.linker_object(objects, defined.sites, machine, merged.part, framed.part, properties.part, effective, loaded.libraries, dynamic_slots, version_config.scripts, version_config.lists)?
  let resolved = symbols.resolve(objects + [linker_object], allow_multiple: multiple, imports: imports)?
  let missing = unresolved.policy(effective)
  let required = unresolved.require_defined(resolved.sites, effective)
  if !required.errors.is_empty() { return Err(failure.LinkError.Report(lines: required.errors)) }
  warnings += required.warnings
  let undefined = unresolved.references(resolved, effective, missing)
  if !undefined.errors.is_empty() { return Err(failure.LinkError.Report(lines: undefined.errors)) }
  warnings += undefined.warnings
  let tolerate = !(missing is unresolved.MissingError) or effective.noinhibit_exec
  let resolution = {...resolved, slots: dynamic_slots, imports: imports, output_kind: effective.output_kind, allow_undefined: tolerate}
  let bind_now = effective.z_now ?? false
  let layout = arrange.arrange(resolution, machine, effective.limits, effective.output_kind, bind_now)?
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
    gdb_index_bytes = debug_index.write_index(index, layout.positions, sections)?
  }
  let pie = effective.output_kind != request.Static and effective.output_kind != request.Relocatable
  let entry = if effective.output_kind == request.Shared and effective.entry == "_start" and "_start" not in resolution.sites { 0 } else { entry_address(effective, resolution, layout)? }
  let random = if effective.build_id == request.Uuid { entropy.secure(16)? } else { b"" }
  let rules = symtab.Rules(discard_all: effective.discard_all, discard_locals: effective.discard_locals, retained: retained, headers: effective.z_sectionheader)
  let debug_path = separate_debug.path_of(effective.output, effective.separate_debug_file)
  let map_lines = if effective.map != null { report_map.lines(resolution, layout, effective.strip == request.StripAll, rules)? } else { [] }
  let unresolved_lines = if !effective.trace_symbols.is_empty() { report_trace.unresolved_lines(resolution, effective.trace_symbols) } else { [] }
  let dependency_lines = if effective.print_dependencies { report_dependencies.lines(resolution) } else { [] }
  let dependency_file_lines = if effective.dependency_file != null { report_dependencies.dependency_file(effective.output, loaded.opened) } else { [] }
  if debug_path != null {
    let split = separate_debug.split(resolution, layout, machine, entry, effective.build_id, random, pie, effective.strip == request.StripAll, debug_path ?? "", effective.compress_debug_sections, rules, gdb_index_bytes)?
    return Ok(Built(image: split.main, removed: removed, groups: groups, debug: split.debug, warnings: warnings, trace_lines: trace_lines, unresolved_lines: unresolved_lines, dependency_lines: dependency_lines, dependency_file_lines: dependency_file_lines, map_lines: map_lines))
  }
  let built = image.image(resolution, layout, machine, entry, effective.strip == request.StripAll, pie, compression: effective.compress_debug_sections, rules: rules, gdb_index: gdb_index_bytes, emit_relocs: effective.emit_relocs)?
  let stamped = digest.stamp(effective.build_id, resolution, layout, built, random)?
  Ok(Built(image: stamped, removed: removed, groups: groups, warnings: warnings, trace_lines: trace_lines, unresolved_lines: unresolved_lines, dependency_lines: dependency_lines, dependency_file_lines: dependency_file_lines, map_lines: map_lines))
}

## Links in memory and returns the output file's bytes. The same request and input contents give the same bytes.
export proc build(wanted: request.Request) -> Result[Bytes, failure.LinkError] {
  Ok(build_report(wanted)?.image)
}

## Links and publishes the output. On failure the output path is untouched.
export proc link(wanted: request.Request) -> Result[Unit, failure.LinkError] {
  let mode = if wanted.output_kind == request.Relocatable { 0o644 } else { 0o755 }
  let built = build_report(wanted)?
  for message in built.warnings { eprint f"xld: warning: {message}" }
  if !built.trace_lines.is_empty() { report.publish_text(request.ToStdout, built.trace_lines.join("\n"))? }
  if wanted.gc_sections {
    if let target = wanted.print_gc_sections { report.gc_sections(target, built.removed)? }
  }
  if wanted.icf != request.IcfOff {
    if let target = wanted.print_icf_sections { report.icf_sections(target, built.groups)? }
  }
  if !built.unresolved_lines.is_empty() { report.publish_text(request.ToStdout, built.unresolved_lines.join("\n"))? }
  if !built.dependency_lines.is_empty() { report.publish_text(request.ToStdout, built.dependency_lines.join("\n"))? }
  let debug_path = separate_debug.path_of(wanted.output, wanted.separate_debug_file)
  if debug_path != null {
    files.publish_pair(wanted.output, built.image, mode, debug_path ?? "", built.debug ?? b"", 0o644)
  } else {
    files.publish(wanted.output, built.image, mode)
  }
  if let target = wanted.dependency_file {
    report.publish_text(target, built.dependency_file_lines.join("\n"))?
  }
  if wanted.map != null {
    let target = wanted.map
    report.publish_text(target, built.map_lines.join("\n"))?
  }
}
