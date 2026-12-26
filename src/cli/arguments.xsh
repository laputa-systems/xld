##! Turns a GNU ld-style command line into a Request. An option that is not implemented is refused, never ignored.
##!
##! The grammar is the donor's (`mold/elf/cmdline.rs`): see `table.xsh` for the options and `link.refuse_unimplemented`
##! for which of them xld can honor. A few places differ on purpose. `-z NAME` that the donor does not know is an error here, where
##! the donor warns. `-R` is always a runtime path, because telling it from `--just-symbols` takes the file system.

use src.cli.identity
use src.cli.table
use src.cli.values
use src.contracts.failure
use src.contracts.request
use src.io.rooting
use src.version.pattern

## What the command line asks for. `announce` holds the version banners `-v` and `-V` print before a link or exit.
export enum Action {
  Link(request.Request, List[Str]),
  ShowVersion(List[Str]),
  ShowHelp(List[Str]),
}

const LIMITS = {input_bytes: 4294967296, output_bytes: 4294967296, sections: 4194304, symbols: 67108864, relocations: 268435456}

# An option found at an argument, with its value and how many arguments it used.
type Matched = {spec: table.Spec, value: Str, used: Int}

# The request so far, and what only the end of the command line decides.
type Progress = {
  wanted: request.Request,
  pie: Bool = false,
  shared: Bool = false,
  relocatable: Bool = false,
  is_static: Bool = false,
  saved_static: List[Bool] = [],
  libraries: List[Str] = [],
  announce: List[Str] = [],
  strip_debug_seen: Bool = false,
  shuffle_seed: Int? = null,
}

pure usage(message: Str) -> failure.LinkError {
  failure.LinkError.Usage(message: message)
}

pure machine_named(name: Str) -> Result[request.Machine, failure.LinkError] {
  if name == "elf_x86_64" { return Ok(request.Amd64) }
  if name == "aarch64linux" or name == "aarch64elf" { return Ok(request.Arm64) }
  Err(failure.unsupported(f"-m {name}"))
}

# The donor's `match_option`: what follows the option's name in the argument, or null when the argument is another option.
# A one-letter name takes one dash. A longer name takes one or two, unless it begins with `--`.
pure rest_after(arg: Str, name: Str) -> Str? {
  if name.starts_with("--") {
    if !arg.starts_with("--") { return null }
    let tail = arg.byte_slice(2)
    let bare = name.byte_slice(2)
    if !tail.starts_with(bare) { return null }
    return tail.byte_slice(bare.byte_len())
  }
  if !arg.starts_with("-") { return null }
  var tail = arg.byte_slice(1)
  if name.byte_len() > 1 and tail.starts_with("-") { tail = tail.byte_slice(1) }
  if !tail.starts_with(name) { return null }
  tail.byte_slice(name.byte_len())
}

# The value of `-z VALUE` or `-zVALUE` at the argument, and the arguments it spans.
pure z_value(argv: List[Str], index: Int) -> Matched? {
  let arg = argv[index]
  let none = table.Spec(form: .ZFlag, name: "", key: "")
  if arg == "-z" {
    if index + 1 >= argv.len() { return null }
    return Matched(spec: none, value: argv[index + 1], used: 2)
  }
  if arg.starts_with("-z") { return Matched(spec: none, value: arg.byte_slice(2), used: 1) }
  null
}

# Whether the spec reads the argument at `index`, and with what value.
pure read(spec: table.Spec, argv: List[Str], index: Int) -> Result[Matched?, failure.LinkError] {
  let arg = argv[index]
  match spec.form {
    table.Flag => {
      let rest = rest_after(arg, spec.name)
      if rest == "" { return Ok(Matched(spec: spec, value: "", used: 1)) }
      Ok(null)
    }
    table.Eq => {
      let rest = rest_after(arg, spec.name)
      if rest != null and rest.starts_with("=") { return Ok(Matched(spec: spec, value: rest.byte_slice(1), used: 1)) }
      Ok(null)
    }
    table.Arg => {
      let rest = rest_after(arg, spec.name)
      if rest == null { return Ok(null) }
      if rest.is_empty() {
        if index + 1 >= argv.len() { return Err(usage(f"option {arg}: argument missing")) }
        return Ok(Matched(spec: spec, value: argv[index + 1], used: 2))
      }
      if spec.name.byte_len() == 1 { return Ok(Matched(spec: spec, value: rest, used: 1)) }
      if rest.starts_with("=") { return Ok(Matched(spec: spec, value: rest.byte_slice(1), used: 1)) }
      Ok(null)
    }
    table.ZFlag => {
      let given = z_value(argv, index)
      if given != null and given.value == spec.name { return Ok(Matched(spec: spec, value: "", used: given.used)) }
      Ok(null)
    }
    table.ZArg => {
      let given = z_value(argv, index)
      if given != null and given.value.starts_with(spec.name + "=") {
        return Ok(Matched(spec: spec, value: given.value.byte_slice(spec.name.byte_len() + 1), used: given.used))
      }
      Ok(null)
    }
    table.Prefix => {
      if arg.starts_with(spec.name) { return Ok(Matched(spec: spec, value: arg.byte_slice(spec.name.byte_len()), used: 1)) }
      Ok(null)
    }
  }
}

pure find(specs: List[table.Spec], argv: List[Str], index: Int) -> Result[Matched?, failure.LinkError] {
  for spec in specs {
    let found = read(spec, argv, index)?
    if found != null { return Ok(found) }
  }
  Ok(null)
}

pure report_to(value: Str) -> request.ReportTo {
  if value.is_empty() or value == "-" { return request.ToStdout }
  request.ToFile(value)
}

pure power_of_two(value: Int) -> Bool {
  value > 0 and value.word_and(value - 1) == 0
}

pure without(items: List[Str], value: Str) -> List[Str] {
  [item for item in items if item != value]
}

pure with_once(items: List[Str], value: Str) -> List[Str] {
  if value in items { return items }
  items + [value]
}

pure debug_compression(value: Str) -> Result[request.DebugCompression, failure.LinkError] {
  if value in ["zlib", "zlib-gabi"] { return Ok(request.DebugZlib(1)) }
  if value == "zstd" { return Ok(request.DebugZstd(3)) }
  if value == "none" { return Ok(request.DebugPlain) }
  let bad = usage(f"invalid --compress-debug-sections argument: {value}")
  if value.starts_with("zlib:") {
    let level = values.number("compress-debug-sections", value.byte_slice(5))?
    if level < 0 or level > 9 { return Err(usage(f"{bad.message} (zlib level must be between 0 and 9)")) }
    return Ok(request.DebugZlib(level))
  }
  if value.starts_with("zstd:") {
    let level = values.number("compress-debug-sections", value.byte_slice(5))?
    if level < 1 or level > 22 { return Err(usage(f"{bad.message} (zstd level must be between 1 and 22)")) }
    return Ok(request.DebugZstd(level))
  }
  Err(bad)
}

pure build_id_named(value: Str) -> Result[request.BuildId, failure.LinkError] {
  match value {
    "none" => Ok(request.NoId)
    "uuid" => Ok(request.Uuid)
    "md5" => Ok(request.Md5)
    "sha1" => Ok(request.Sha1)
    "sha256" => Ok(request.Sha256)
    "fast" => Ok(request.Sha256)
    else => {
      if value.starts_with("0x") or value.starts_with("0X") { return Ok(request.Hex(values.build_id_bytes(value)?)) }
      Err(usage(f"invalid --build-id argument: {value}"))
    }
  }
}

pure hash_style_named(value: Str) -> Result[request.HashStyle, failure.LinkError] {
  match value {
    "sysv" => Ok(request.HashSysv)
    "gnu" => Ok(request.HashGnu)
    "both" => Ok(request.HashBoth)
    "none" => Ok(request.HashNone)
    else => Err(usage(f"invalid --hash-style argument: {value}"))
  }
}

pure icf_named(value: Str) -> Result[request.Icf, failure.LinkError] {
  match value {
    "all" => Ok(request.IcfAll)
    "safe" => Ok(request.IcfSafe)
    "none" => Ok(request.IcfOff)
    else => Err(usage(f"unknown --icf argument: {value}"))
  }
}

pure add_input(progress: Progress, input: request.Input) -> Progress {
  var next = progress
  next.wanted.inputs += [input]
  next
}

# Applies the action named by `key`. The keys are those of table.xsh.
pure apply(progress: Progress, key: Str, value: Str) -> Result[Progress, failure.LinkError] {
  var r = progress
  match key {
    "ignore" => r = progress
    "color-auto" => r.wanted.color_diagnostics = false
    "color-always" => r.wanted.color_diagnostics = true
    "color-never" => r.wanted.color_diagnostics = false
    "show-version" => r.announce += [identity.VERSION]
    "show-version-details" => r.announce += [identity.details()]
    "start-lib" => r = add_input(r, request.State(request.StartLib))
    "end-lib" => r = add_input(r, request.State(request.EndLib))
    "export-dynamic" => r.wanted.export_dynamic = true
    "no-export-dynamic" => r.wanted.export_dynamic = false
    "Bsymbolic" => r.wanted.bsymbolic = request.BindAll
    "Bsymbolic-functions" => r.wanted.bsymbolic = request.BindFunctions
    "Bsymbolic-non-weak" => r.wanted.bsymbolic = request.BindNonWeak
    "Bsymbolic-non-weak-functions" => r.wanted.bsymbolic = request.BindNonWeakFunctions
    "Bno-symbolic" => r.wanted.bsymbolic = request.BindNone
    "exclude-libs" => r.wanted.exclude_libs += value.replace(":", with: ",").split(",")
    "emit-relocs" => {
      r.wanted.emit_relocs = true
      r.wanted.discard_locals = false
    }
    "Map" => r.wanted.map = report_to(value)
    "print-dependencies" => r.wanted.print_dependencies = true
    "print-map" => { if r.wanted.map == null { r.wanted.map = request.ToStdout } }
    "Bstatic" => {
      r.is_static = true
      r = add_input(r, request.State(request.StaticLinking(true)))
    }
    "Bdynamic" => {
      r.is_static = false
      r = add_input(r, request.State(request.StaticLinking(false)))
    }
    "shared" => r.shared = true
    "spare-dynamic-tags" => r.wanted.spare_dynamic_tags = values.number("spare-dynamic-tags", value)?
    "spare-program-headers" => r.wanted.spare_program_headers = values.number("spare-program-headers", value)?
    "start-stop" => r.wanted.start_stop = true
    "dependency-file" => r.wanted.dependency_file = if value.is_empty() { null } else { report_to(value) }
    "defsym" => r.wanted.defsyms += [values.defsym(value)?]
    "default-symver" => r.wanted.default_symver = true
    "noinhibit-exec" => r.wanted.noinhibit_exec = true
    "shuffle-sections" => r.wanted.shuffle_sections = request.ShuffledRandomly
    "shuffle-sections=" => {
      let seed = values.number("shuffle-sections", value)?
      r.wanted.shuffle_sections = request.ShuffledSeed(seed)
      r.shuffle_seed = seed
    }
    "reverse-sections" => r.wanted.shuffle_sections = request.Reversed
    "rosegment" => r.wanted.rosegment = true
    "no-rosegment" => r.wanted.rosegment = false
    "trace-symbol" => r.wanted.trace_symbols += [value]
    "filler" => r.wanted.filler = values.hex("filler", value)?.word_and(255)
    "library-path" => r.wanted.library_paths += [value]
    "sysroot" => r.wanted.sysroot = value
    "unique" => {
      match pattern.compile(value) {
        Ok(_) => r.wanted.unique_globs += [value]
        Err(_) => { return Err(usage(f"-unique: invalid glob pattern: {value}")) }
      }
    }
    "unresolved-symbols" => {
      if value in ["report-all", "ignore-in-shared-libs"] {
        r.wanted.report_undefined = true
      } else if value in ["ignore-all", "ignore-in-object-files"] {
        r.wanted.report_undefined = false
      } else {
        return Err(usage(f"unknown --unresolved-symbols argument: {value}"))
      }
    }
    "--undefined-glob" => r.wanted.undefined_globs += [value]
    "require-defined" => r.wanted.require_defined += [value]
    "init" => r.wanted.init = value
    "fini" => r.wanted.fini = value
    "hash-style" => r.wanted.hash_style = hash_style_named(value)?
    "soname" => r.wanted.soname = value
    "audit" => r.wanted.audit += [value]
    "depaudit" => r.wanted.depaudit += [value]
    "allow-multiple-definition" => r.wanted.allow_multiple_definition = true
    "apply-dynamic-relocs" => r.wanted.apply_dynamic_relocs = true
    "no-apply-dynamic-relocs" => r.wanted.apply_dynamic_relocs = false
    "trace" => r.wanted.trace = true
    "eh-frame-hdr" => r.wanted.eh_frame_hdr = true
    "no-eh-frame-hdr" => r.wanted.eh_frame_hdr = false
    "pie" => r.pie = true
    "no-pie" => r.pie = false
    "relax" => r.wanted.relax = true
    "no-relax" => r.wanted.relax = false
    "gdb-index" => r.wanted.gdb_index = true
    "no-gdb-index" => r.wanted.gdb_index = false
    "relocatable" => r.relocatable = true
    "relocatable-merge-sections" => r.wanted.relocatable_merge_sections = true
    "pack-dyn-relocs=relr" => r.wanted.pack_dyn_relocs = request.PackRelr
    "pack-dyn-relocs=android" => r.wanted.pack_dyn_relocs = request.PackAndroid
    "pack-dyn-relocs=android+relr" => r.wanted.pack_dyn_relocs = request.PackAndroidRelr
    "pack-dyn-relocs=none" => r.wanted.pack_dyn_relocs = request.PackNone
    "--use-android-relr-tags" => r.wanted.use_android_relr_tags = true
    "no-use-android-relr-tags" => r.wanted.use_android_relr_tags = false
    "package-metadata=" => r.wanted.package_metadata = values.package_metadata(value)?
    "directory" => r.wanted.directory = value
    "chroot" => r.wanted.chroot = value
    "warn-common" => r.wanted.warn_common = true
    "no-warn-common" => r.wanted.warn_common = false
    "warn-rwx-segments" => r.wanted.warn_rwx_segments = true
    "no-warn-rwx-segments" => r.wanted.warn_rwx_segments = false
    "error-rwx-segments" => r.wanted.error_rwx_segments = true
    "no-error-rwx-segments" => r.wanted.error_rwx_segments = false
    "warn-shared-textrel" => r.wanted.warn_shared_textrel = true
    "warn-textrel" => r.wanted.warn_textrel = true
    "enable-new-dtags" => r.wanted.enable_new_dtags = true
    "disable-new-dtags" => r.wanted.enable_new_dtags = false
    "--execute-only" => r.wanted.execute_only = true
    "zero-to-bss" => r.wanted.zero_to_bss = true
    "compact-debug" => r.wanted.compact_debug = true
    "compress-debug-sections" => r.wanted.compress_debug_sections = debug_compression(value)?
    "wrap" => r.wanted.wrap += [value]
    "--omagic" => {
      r.wanted.omagic = true
      r.is_static = true
      r = add_input(r, request.State(request.StaticLinking(true)))
    }
    "--no-omagic" => r.wanted.omagic = false
    "--oformat" => {
      if value != "binary" { return Err(usage(f"--oformat: {value} is not supported")) }
      r.wanted.oformat_binary = true
    }
    "retain-symbols-file" => r.wanted.retain_symbols_file = value
    "section-align" => {
      let pair = values.name_value("--section-align", value)?
      let alignment = values.number("section-align", pair.value)?
      if !power_of_two(alignment) { return Err(usage(f"--section-align={value}: value must be a power of 2")) }
      r.wanted.section_align[pair.name] = alignment
    }
    "section-start" => {
      let pair = values.name_value("--section-start", value)?
      r.wanted.section_start[pair.name] = values.hex("section-start", pair.value)?
    }
    "section-order" => r.wanted.section_order = values.section_order(value)?
    "Tbss" => r.wanted.section_start[".bss"] = values.hex("Tbss", value)?
    "Tdata" => r.wanted.section_start[".data"] = values.hex("Tdata", value)?
    "Ttext" => r.wanted.section_start[".text"] = values.hex("Ttext", value)?
    "Ttext-segment" => r.wanted.ttext_segment = values.number("Ttext-segment", value)?
    "repro" => r.wanted.repro = true
    "z-now" => r.wanted.z_now = true
    "z-lazy" => r.wanted.z_now = false
    "z-cet-report=none" => r.wanted.z_cet_report = request.ReportNone
    "z-cet-report=warning" => r.wanted.z_cet_report = request.ReportWarning
    "z-cet-report=error" => r.wanted.z_cet_report = request.ReportError
    "z-bti-report=none" => r.wanted.z_bti_report = request.ReportNone
    "z-bti-report=warning" => r.wanted.z_bti_report = request.ReportWarning
    "z-bti-report=error" => r.wanted.z_bti_report = request.ReportError
    "z-gcs-report=none" => r.wanted.z_gcs_report = request.ReportNone
    "z-gcs-report=warning" => r.wanted.z_gcs_report = request.ReportWarning
    "z-gcs-report=error" => r.wanted.z_gcs_report = request.ReportError
    "z-gcs-report-dynamic=none" => r.wanted.z_gcs_report_dynamic = request.ReportNone
    "z-gcs-report-dynamic=warning" => r.wanted.z_gcs_report_dynamic = request.ReportWarning
    "z-gcs-report-dynamic=error" => r.wanted.z_gcs_report_dynamic = request.ReportError
    "z-execstack" => r.wanted.z_execstack = true
    "z-noexecstack" => r.wanted.z_execstack = false
    "z-execstack-if-needed" => r.wanted.z_execstack_if_needed = true
    "z-max-page-size" => {
      let size = values.number("-z max-page-size", value)?
      if !power_of_two(size) { return Err(usage(f"-z max-page-size {value}: value must be a power of 2")) }
      r.wanted.z_max_page_size = size
    }
    "z-start-stop-visibility=protected" => r.wanted.z_start_stop_visibility_protected = true
    "z-start-stop-visibility=hidden" => r.wanted.z_start_stop_visibility_protected = false
    "z-relro" => r.wanted.z_relro = true
    "z-norelro" => r.wanted.z_relro = false
    "z-defs" => r.wanted.report_undefined = true
    "z-undefs" => r.wanted.report_undefined = false
    "z-nodlopen" => r.wanted.z_dlopen = false
    "z-nodelete" => r.wanted.z_delete = false
    "z-nocopyreloc" => r.wanted.z_copyreloc = false
    "z-nodump" => r.wanted.z_dump = false
    "z-global" => r.wanted.z_global = true
    "z-initfirst" => r.wanted.z_initfirst = true
    "z-interpose" => r.wanted.z_interpose = true
    "z-ibt" => r.wanted.z_ibt = true
    "z-force-bti" => r.wanted.z_force_bti = true
    "z-pac-plt" => r.wanted.z_pac_plt = true
    "z-gcs=implicit" => r.wanted.z_gcs = request.GcsImplicit
    "z-gcs=never" => r.wanted.z_gcs = request.GcsNever
    "z-gcs=always" => r.wanted.z_gcs = request.GcsAlways
    "z-keep-text-section-prefix" => r.wanted.z_keep_text_section_prefix = true
    "z-nokeep-text-section-prefix" => r.wanted.z_keep_text_section_prefix = false
    "z-shstk" => r.wanted.z_shstk = true
    "z-text" => r.wanted.z_text = true
    "z-notext" => r.wanted.z_text = false
    "z-textoff" => r.wanted.z_text = false
    "z-origin" => r.wanted.z_origin = true
    "z-nodefaultlib" => r.wanted.z_nodefaultlib = true
    "separate-debug-file=" => r.wanted.separate_debug_file = value
    "separate-debug-file" => r.wanted.separate_debug_file = ""
    "no-separate-debug-file" => r.wanted.separate_debug_file = null
    "z-separate-loadable-segments" => r.wanted.z_separate_code = request.PagesSplitAll
    "z-separate-code" => r.wanted.z_separate_code = request.PagesSplitCode
    "z-noseparate-code" => r.wanted.z_separate_code = request.PagesOverlap
    "z-stack-size" => r.wanted.z_stack_size = values.number("-z stack-size", value)?
    "z-dynamic-undefined-weak" => r.wanted.z_dynamic_undefined_weak = true
    "z-nodynamic-undefined-weak" => r.wanted.z_dynamic_undefined_weak = false
    "z-sectionheader" => r.wanted.z_sectionheader = true
    "z-nosectionheader" => r.wanted.z_sectionheader = false
    "z-rodynamic" => r.wanted.z_rodynamic = true
    "z-x86-64-v2" => r.wanted.z_x86_64_isa_level = r.wanted.z_x86_64_isa_level.word_or(2)
    "z-x86-64-v3" => r.wanted.z_x86_64_isa_level = r.wanted.z_x86_64_isa_level.word_or(4)
    "z-x86-64-v4" => r.wanted.z_x86_64_isa_level = r.wanted.z_x86_64_isa_level.word_or(8)
    "z-rewrite-endbr" => r.wanted.z_rewrite_endbr = true
    "z-norewrite-endbr" => r.wanted.z_rewrite_endbr = false
    "nmagic" => r.wanted.nmagic = true
    "no-nmagic" => r.wanted.nmagic = false
    "fatal-warnings" => r.wanted.fatal_warnings = true
    "no-fatal-warnings" => r.wanted.fatal_warnings = false
    "no-warnings" => r.wanted.no_warnings = true
    "demangle" => r.wanted.demangle = true
    "no-demangle" => r.wanted.demangle = false
    "gc-sections" => r.wanted.gc_sections = true
    "no-gc-sections" => r.wanted.gc_sections = false
    "gc-keep-exported" => r.wanted.gc_keep_exported = true
    "no-gc-keep-exported" => r.wanted.gc_keep_exported = false
    "print-gc-sections" => r.wanted.print_gc_sections = request.ToStdout
    "print-gc-sections=" => r.wanted.print_gc_sections = if value.is_empty() { null } else { request.ToFile(value) }
    "no-print-gc-sections" => r.wanted.print_gc_sections = null
    "discard-section" => r.wanted.discard_sections = with_once(r.wanted.discard_sections, value)
    "no-discard-section" => r.wanted.discard_sections = without(r.wanted.discard_sections, value)
    "icf" => r.wanted.icf = icf_named(value)?
    "no-icf" => r.wanted.icf = request.IcfOff
    "ignore-data-address-equality" => r.wanted.ignore_data_address_equality = true
    "image-base" => r.wanted.image_base = values.number("image-base", value)?
    "physical-image-base" => r.wanted.physical_image_base = values.number("physical-image-base", value)?
    "print-icf-sections" => r.wanted.print_icf_sections = request.ToStdout
    "print-icf-sections=" => r.wanted.print_icf_sections = if value.is_empty() { null } else { request.ToFile(value) }
    "no-print-icf-sections" => r.wanted.print_icf_sections = null
    "discard-all" => r.wanted.discard_all = true
    "discard-locals" => r.wanted.discard_locals = true
    "discard-none" => {
      r.wanted.discard_all = false
      r.wanted.discard_locals = false
    }
    "strip-all" => r.wanted.strip = request.StripAll
    "strip-debug" => {
      if r.wanted.strip != request.StripAll { r.wanted.strip = request.StripDebug }
      r.strip_debug_seen = true
    }
    "warn-unresolved-symbols" => r.wanted.error_unresolved = false
    "error-unresolved-symbols" => r.wanted.error_unresolved = true
    "rpath" => r.wanted.rpaths = with_once(r.wanted.rpaths, value)
    "R" => r.wanted.rpaths = with_once(r.wanted.rpaths, value)
    "--undefined-version" => r.wanted.undefined_version = true
    "no-undefined-version" => r.wanted.undefined_version = false
    "undefined" => r.wanted.undefined += [value]
    "build-id" => r.wanted.build_id = request.Sha1
    "build-id=" => r.wanted.build_id = build_id_named(value)?
    "no-build-id" => r.wanted.build_id = request.NoId
    "--format" => {
      if value == "binary" { return Err(usage("xld does not support `-b binary`. Convert the file into an object file first")) }
      return Err(usage(f"unknown command line option: -b {value}"))
    }
    "allow-shlib-undefined" => r.wanted.allow_shlib_undefined = true
    "no-allow-shlib-undefined" => r.wanted.allow_shlib_undefined = false
    "m" => r.wanted.machine = machine_named(value)?
    "filter" => r.wanted.filters += [value]
    "auxiliary" => r.wanted.auxiliaries += [value]
    "version-script" => r.wanted.version_scripts += [value]
    "dynamic-list" => {
      r.wanted.bsymbolic = request.BindAll
      r.wanted.dynamic_list += [request.DynamicFile(value)]
    }
    "dynamic-list-data" => r.wanted.dynamic_list_data = true
    "--export-dynamic-symbol" => r.wanted.dynamic_list += [request.DynamicPattern(value)]
    "--export-dynamic-symbol-list" => r.wanted.dynamic_list += [request.DynamicFile(value)]
    "entry" => r.wanted.entry = value
    "as-needed" => r = add_input(r, request.State(request.AsNeeded(true)))
    "no-as-needed" => r = add_input(r, request.State(request.AsNeeded(false)))
    "whole-archive" => r = add_input(r, request.State(request.WholeArchive(true)))
    "no-whole-archive" => r = add_input(r, request.State(request.WholeArchive(false)))
    "--library" => {
      if value not in r.libraries {
        r.libraries += [value]
        r = add_input(r, request.Library(value))
      }
    }
    "script" => r = add_input(r, request.Script(value))
    "push-state" => {
      r.saved_static += [r.is_static]
      r = add_input(r, request.State(request.PushState))
    }
    "pop-state" => {
      if r.saved_static.is_empty() { return Err(usage("no state pushed before popping")) }
      r.is_static = r.saved_static[r.saved_static.len() - 1]
      r.saved_static = r.saved_static[0..r.saved_static.len() - 1]
      r = add_input(r, request.State(request.PopState))
    }
    "start-group" => r = add_input(r, request.StartGroup)
    "end-group" => r = add_input(r, request.EndGroup)
    "--output" => r.wanted.output = value
    "dynamic-linker" => r.wanted.dynamic_linker = value
    "no-dynamic-linker" => r.wanted.dynamic_linker = null
    "(" => r = add_input(r, request.StartGroup)
    ")" => r = add_input(r, request.EndGroup)
    else => { return Err(usage(f"internal error: the option table names no action {key}")) }
  }
  Ok(r)
}

# What the command line decides only as a whole.
pure rooted_report(root: Str, target: request.ReportTo?) -> request.ReportTo? {
  if target == null { return null }
  let given = target ?? request.ToStdout
  match given {
    request.ToStdout => request.ToStdout
    request.ToFile(path) => request.ToFile(rooting.join(root, path))
  }
}

pure finish(progress: Progress) -> Result[request.Request, failure.LinkError] {
  var r = progress.wanted
  let is_static = progress.is_static or progress.relocatable
  if progress.relocatable {
    r.output_kind = request.Relocatable
  } else if progress.shared and !progress.pie {
    r.output_kind = request.Shared
  } else if progress.pie and is_static {
    r.output_kind = request.StaticPie
  } else if progress.pie {
    r.output_kind = request.Pie
  } else if progress.is_static {
    r.output_kind = request.Static
  } else {
    r.output_kind = request.Exec
  }
  if r.retain_symbols_file != null {
    if r.strip == request.StripAll {
      r.strip = if progress.strip_debug_seen { request.StripDebug } else { request.KeepAll }
    }
    r.discard_all = false
  }
  if !progress.shared and !r.filters.is_empty() {
    return Err(usage("-filter may not be used without -shared"))
  }
  if !progress.shared and !r.auxiliaries.is_empty() { return Err(usage("-auxiliary may not be used without -shared")) }
  if !r.section_start.is_empty() and !r.section_order.is_empty() {
    return Err(usage("--section-start may not be used with --section-order"))
  }
  if r.strip == request.StripAll and r.emit_relocs and !progress.relocatable {
    return Err(usage("--strip-all may not be used with --emit-relocs"))
  }
  if r.chroot != null {
    let root = r.chroot ?? ""
    if !root.is_empty() {
      r.map = rooted_report(root, r.map)
      r.dependency_file = rooted_report(root, r.dependency_file)
    }
  }
  if r.sysroot != null {
    let root = r.sysroot ?? ""
    var paths: List[Str] = []
    for path in r.library_paths {
      if path.starts_with("=") {
        paths += [root + path.byte_slice(1)]
      } else if path.starts_with("$SYSROOT") {
        paths += [root + path.byte_slice(8)]
      } else {
        paths += [path]
      }
    }
    r.library_paths = paths
  }
  if is_static or (progress.shared and !progress.pie) { r.dynamic_linker = null }
  if progress.relocatable {
    r.gc_sections = false
    r.discard_all = false
    r.discard_locals = false
    if r.strip == request.StripAll { r.strip = request.StripDebug }
  }
  if r.separate_debug_file == "" { r.separate_debug_file = r.output + ".dbg" }
  if r.shuffle_sections is request.ShuffledRandomly and progress.shuffle_seed != null {
    r.shuffle_sections = request.ShuffledSeed(progress.shuffle_seed ?? 0)
  }
  if r.oformat_binary { r.strip = request.StripAll }
  Ok(r)
}

# Whether any input names something to read.
pure names_input(inputs: List[request.Input]) -> Bool {
  for input in inputs {
    match input {
      request.File(_) => { return true }
      request.Library(_) => { return true }
      request.Script(_) => { return true }
      else => ()
    }
  }
  false
}

## Parses the arguments after the program name.
export pure parse(argv: List[Str]) -> Result[Action, failure.LinkError] {
  if argv.len() > 0 and argv[0] in ["-run", "--run"] { return Err(failure.unsupported("--run")) }
  let specs = table.table()
  var progress = Progress(wanted: request.Request(inputs: [], limits: LIMITS))
  var index = 0
  while index < argv.len() {
    let option = argv[index]
    if !option.starts_with("-") {
      progress = add_input(progress, request.File(option))
      index += 1
      continue
    }
    let found = find(specs, argv, index)?
    if found == null {
      let spelled = if option == "-z" and index + 1 < argv.len() { f"-z {argv[index + 1]}" } else { option }
      return Err(usage(f"unknown command line option: {spelled}"))
    }
    index += found.used
    if found.spec.key == "help" { return Ok(ShowHelp(progress.announce + [identity.usage()])) }
    if found.spec.key == "version" { return Ok(ShowVersion(progress.announce + [identity.VERSION])) }
    progress = apply(progress, found.spec.key, found.value)?
  }
  if !progress.announce.is_empty() and !names_input(progress.wanted.inputs) {
    return Ok(ShowVersion(progress.announce))
  }
  Ok(Link(finish(progress)?, progress.announce))
}
