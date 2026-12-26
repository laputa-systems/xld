use src.cli.arguments
use src.cli.table
use src.cli.values
use src.contracts.failure
use src.contracts.request
use src.link

const NOTHING = request.Request(inputs: [], limits: request.Limits())

pure parsed(argv: List[Str]) -> request.Request {
  match arguments.parse(argv) {
    Ok(action) => {
      match action {
        arguments.Link(wanted, _) => wanted
        arguments.ShowVersion(_) => NOTHING
        arguments.ShowHelp(_) => NOTHING
      }
    }
    Err(problem) => {
      assert false, f"{argv.join(" ")}: {problem.message}"
      NOTHING
    }
  }
}

# The message of the refusal, or "" when the arguments parse.
pure parse_failure(argv: List[Str]) -> Str {
  match arguments.parse(argv) {
    Ok(_) => ""
    Err(problem) => problem.message
  }
}

# The option that link.refuse_unimplemented names, or "" when it lets the request through.
pure refused_option(argv: List[Str]) -> Str {
  match link.refuse_unimplemented(parsed(argv)) {
    Ok(_) => ""
    Err(problem) => problem.message.replace("unsupported: ", with: "")
  }
}

test values_join_or_separate {
  assert parsed(["-o", "out"]).output == "out"
  assert parsed(["-oout"]).output == "out"
  assert parsed(["--output=out"]).output == "out"
  assert parsed(["--output", "out"]).output == "out"
  assert parsed(["-e", "main"]).entry == "main"
  assert parsed(["-emain"]).entry == "main"
  assert parsed(["--entry=main"]).entry == "main"
  assert parsed(["-entry", "main"]).entry == "main"
  assert parsed(["-L", "a", "-Lb", "--library-path=c", "-library-path", "d"]).library_paths == ["a", "b", "c", "d"]
}

test report_options_choose_their_destinations {
  assert parsed(["-Map=out.map"]).map == request.ToFile("out.map")
  assert parsed(["-Map=-"]).map == request.ToStdout
  assert parsed(["--print-map"]).map == request.ToStdout
  assert parsed(["--dependency-file=dep"]).dependency_file == request.ToFile("dep")
  assert parsed(["--dependency-file=-"]).dependency_file == request.ToStdout
  assert parsed(["--dependency-file="]).dependency_file == null
  assert parsed(["--trace"]).trace
  assert parsed(["-y", "x"]).trace_symbols == ["x"]
  assert parsed(["--print-dependencies"]).print_dependencies
}

test the_last_of_a_repeated_option_wins_and_lists_collect {
  assert parsed(["-o", "one", "-o", "two"]).output == "two"
  assert parsed(["-u", "a", "--undefined=b", "-ua"]).undefined == ["a", "b", "a"]
  assert parsed(["--defsym=x=8", "--defsym", "y=z"]).defsyms == [
    request.Defsym(name: "x", value: request.DefsymAddress(8)),
    request.Defsym(name: "y", value: request.DefsymSymbol("z")),
  ]
}

test single_letter_options_swallow_what_follows_as_the_donor_does {
  assert parsed(["-output"]).output == "utput"
  assert parsed(["-execute-only"]).entry == "xecute-only"
  assert parsed(["-export-dynamic"]).export_dynamic
  assert parsed(["--export-dynamic"]).export_dynamic
  assert parse_failure(["--e"]) == "unknown command line option: --e"
  assert parse_failure(["-execute-only"]) == ""
}

test inputs_keep_command_line_order {
  let wanted = parsed(["a.o", "-lc", "b.o", "-L", "d", "-lm", "-lc", "c.o"])
  assert wanted.inputs == [
    request.File("a.o"), request.Library("c"), request.File("b.o"), request.Library("m"), request.File("c.o"),
  ]
  assert wanted.library_paths == ["d"]
  assert parsed(["-T", "ld.script", "--script=other"]).inputs == [request.Script("ld.script"), request.Script("other")]
}

test groups_and_reader_state_sit_at_their_position {
  let wanted = parsed([
    "--start-group", "a.o", "-(", "b.o", "-)", "--end-group",
    "--whole-archive", "-la", "--no-whole-archive", "--as-needed", "-Bstatic", "--push-state", "-Bdynamic", "--pop-state",
    "--no-as-needed", "--start-lib", "c.o", "--end-lib",
  ])
  assert wanted.inputs == [
    request.StartGroup, request.File("a.o"), request.StartGroup, request.File("b.o"), request.EndGroup, request.EndGroup,
    request.State(request.WholeArchive(true)), request.Library("a"), request.State(request.WholeArchive(false)),
    request.State(request.AsNeeded(true)), request.State(request.StaticLinking(true)), request.State(request.PushState),
    request.State(request.StaticLinking(false)), request.State(request.PopState),
    request.State(request.AsNeeded(false)), request.State(request.StartLib), request.File("c.o"), request.State(request.EndLib),
  ]
  assert parse_failure(["--pop-state"]) == "no state pushed before popping"
}

test output_kind_follows_static_pie_shared_and_relocatable {
  assert parsed(["-static"]).output_kind == request.Static
  assert parsed(["a.o"]).output_kind == request.Exec
  assert parsed(["-pie"]).output_kind == request.Pie
  assert parsed(["-static", "-pie"]).output_kind == request.StaticPie
  assert parsed(["-pie", "-static"]).output_kind == request.StaticPie
  assert parsed(["-pie", "--no-pie"]).output_kind == request.Exec
  assert parsed(["-shared"]).output_kind == request.Shared
  assert parsed(["--shared", "-pie"]).output_kind == request.Pie
  assert parsed(["-r"]).output_kind == request.Relocatable
  assert parsed(["-static", "--push-state", "-Bdynamic", "--pop-state", "-pie"]).output_kind == request.StaticPie
  assert parsed(["--dynamic-linker=/lib/ld.so", "-shared"]).dynamic_linker == null
  assert parsed(["-I", "/lib/ld.so"]).dynamic_linker == "/lib/ld.so"
  assert parsed(["-static", "-I", "/lib/ld.so"]).dynamic_linker == null
}

test enum_valued_options {
  assert parsed(["--build-id"]).build_id == request.Sha1
  assert parsed(["--build-id=sha256"]).build_id == request.Sha256
  assert parsed(["--build-id=fast"]).build_id == request.Sha256
  assert parsed(["--build-id=md5"]).build_id == request.Md5
  assert parsed(["--build-id=uuid"]).build_id == request.Uuid
  assert parsed(["--build-id=none"]).build_id == request.NoId
  assert parsed(["--build-id", "--no-build-id"]).build_id == request.NoId
  assert parsed(["--build-id=0x00ff10"]).build_id == request.Hex(bytes.from_ints([0, 255, 16])?)
  assert parsed(["-s"]).strip == request.StripAll
  assert parsed(["--strip-debug"]).strip == request.StripDebug
  assert parsed(["-S"]).strip == request.StripDebug
  assert parsed(["--hash-style=gnu"]).hash_style == request.HashGnu
  assert parsed(["--hash-style", "both"]).hash_style == request.HashBoth
  assert parsed(["-Bsymbolic-functions"]).bsymbolic == request.BindFunctions
  assert parsed(["-Bsymbolic", "-Bno-symbolic"]).bsymbolic == request.BindNone
  assert parsed(["--icf=all"]).icf == request.IcfAll
  assert parsed(["--icf=safe", "--no-icf"]).icf == request.IcfOff
  assert parsed(["--compress-debug-sections=zlib:9"]).compress_debug_sections == request.DebugZlib(9)
  assert parsed(["--compress-debug-sections=zstd"]).compress_debug_sections == request.DebugZstd(3)
  assert parsed(["--pack-dyn-relocs=relr"]).pack_dyn_relocs == request.PackRelr
  assert parsed(["-z", "pack-relative-relocs"]).pack_dyn_relocs == request.PackRelr
  assert parsed(["--print-gc-sections"]).print_gc_sections == request.ToStdout
  assert parsed(["--print-gc-sections=log"]).print_gc_sections == request.ToFile("log")
  assert parsed(["--shuffle-sections=7"]).shuffle_sections == request.ShuffledSeed(7)
  assert parsed(["-z", "separate-code"]).z_separate_code == request.PagesSplitCode
  assert parsed(["-z", "gcs=always"]).z_gcs == request.GcsAlways
  assert parsed(["-z", "bti-report=error"]).z_bti_report == request.ReportError
}

test placement_options_keep_their_state_and_refusals {
  assert parsed(["--shuffle-sections=42", "--reverse-sections", "--shuffle-sections"]).shuffle_sections == request.ShuffledSeed(42)
  assert parsed(["--reverse-sections"]).shuffle_sections == request.Reversed
  assert parsed(["--shuffle-sections"]).shuffle_sections == request.ShuffledRandomly
  assert parse_failure(["--unique=*foo["]) == "-unique: invalid glob pattern: *foo["
  assert parsed(["--unique=*foo*"]).unique_globs == ["*foo*"]
  assert parsed(["--discard-section=.a", "--discard-section=.b", "--no-discard-section=.a"]).discard_sections == [".b"]
  assert parsed(["-z", "keep-text-section-prefix"]).z_keep_text_section_prefix
  assert parsed(["-z", "nokeep-text-section-prefix"]).z_keep_text_section_prefix == false
  assert parse_failure(["--section-start=.a=0x1", "--section-order=TEXT"]) == "--section-start may not be used with --section-order"
  assert refused_option(["-static", "--image-base=0x400000", "--physical-image-base=0x400000", "--Ttext-segment=0x400000", "a.o"]) == ""
  assert refused_option(["-static", "--section-start=.text=0x400000", "--section-align=.text=64", "--discard-section=.x", "--filler=0", "a.o"]) == ""
  assert refused_option(["-static", "--section-order=TEXT DATA BSS RODATA", "--shuffle-sections=1", "--reverse-sections", "--unique=*x*", "-z", "keep-text-section-prefix", "a.o"]) == ""
}

test z_options_take_a_separate_or_joined_value {
  assert parsed(["-z", "now"]).z_now == true
  assert parsed(["-znow"]).z_now == true
  assert parsed(["-z", "lazy"]).z_now == false
  assert parsed(["-z", "max-page-size=4096"]).z_max_page_size == 4096
  assert parsed(["-zmax-page-size=0x10000"]).z_max_page_size == 65536
  assert parsed(["-z", "stack-size=0x800000"]).z_stack_size == 8388608
  assert parsed(["-z", "relro", "-z", "norelro"]).z_relro == false
  assert parsed(["-z", "muldefs"]).allow_multiple_definition
  assert parsed(["-z", "defs"]).report_undefined == true
  assert parsed(["--no-undefined", "-z", "undefs"]).report_undefined == false
  assert parse_failure(["-z", "max-page-size=3000"]) == "-z max-page-size 3000: value must be a power of 2"
  assert parse_failure(["-z", "bogus"]) == "unknown command line option: -z bogus"
  assert parse_failure(["-zbogus"]) == "unknown command line option: -zbogus"
  assert parse_failure(["-z"]) == "unknown command line option: -z"
}

test numbers_and_addresses {
  assert parsed(["--image-base=0x400000"]).image_base == 4194304
  assert parsed(["--image-base", "010"]).image_base == 8
  assert (parsed(["--Ttext=0x1000"]).section_start.get(".text") ?? 0) == 4096
  let starts = parsed(["--Tdata=2000", "--section-start=.foo=0x3000"]).section_start
  assert (starts.get(".data") ?? 0) == 8192
  assert (starts.get(".foo") ?? 0) == 12288
  assert parsed(["--Ttext-segment=0x10000"]).ttext_segment == 65536
  assert (parsed(["--Tbss=0xffffffff80000000"]).section_start.get(".bss") ?? 0) == -2147483648
  assert (parsed(["--section-align=.text=64"]).section_align.get(".text") ?? 0) == 64
  assert parsed(["--filler=0x1ff"]).filler == 255
  assert parse_failure(["--image-base=zz"]) == "option -image-base: not a number: zz"
  assert parse_failure(["--Ttext=zz"]) == "option -Ttext: not a hexadecimal number"
  assert parse_failure(["--section-align=.text=3"]) == "--section-align=.text=3: value must be a power of 2"
  assert parse_failure(["--section-start=.text"]) == "--section-start: syntax error: .text"
  assert parse_failure(["--defsym=x"]) == "-defsym: syntax error: x"
  assert parse_failure(["--defsym=x=0xzz"]) == "-defsym: not a number: 0xzz"
  assert values.c_number("0") == 0
  assert values.c_number("32") == 32
  assert values.c_number("040") == 32
  assert values.c_number("0x20") == 32
  assert values.c_number("+0X20") == 32
  assert values.c_number(" \t+040") == 32
  assert values.c_number("-0x20") == -32
  assert values.c_number("0xffffffffffffffff") == -1
  assert values.c_number("9223372036854775807") == 9223372036854775807
  assert values.c_number("9223372036854775808") == -9223372036854775807 - 1
  assert values.c_number("18446744073709551615") == -1
  for text in ["", " ", "+", "08", "0x", "0x+1", "1 ", "1x", "0x10000000000000000", "18446744073709551616"] {
    assert values.c_number(text) == null, text
  }
  assert (values.number("t", "-8") ?? 0) == -8
}

test defsym_takes_the_full_unsigned_64_bit_range {
  let wanted = parsed([
    "--defsym=max_dec=18446744073709551615", "--defsym=max_hex=0xffffffffffffffff", "--defsym=zero=0",
    "--defsym=neg_dec=-1", "--defsym=neg_hex=-0x1", "--defsym=pos_dec=+1",
  ])
  assert wanted.defsyms == [
    request.Defsym(name: "max_dec", value: request.DefsymAddress(-1)),
    request.Defsym(name: "max_hex", value: request.DefsymAddress(-1)),
    request.Defsym(name: "zero", value: request.DefsymAddress(0)),
    request.Defsym(name: "neg_dec", value: request.DefsymAddress(-1)),
    request.Defsym(name: "neg_hex", value: request.DefsymAddress(-1)),
    request.Defsym(name: "pos_dec", value: request.DefsymAddress(1)),
  ]
  assert parsed(["--defsym=min_neg=-9223372036854775808"]).defsyms == [
    request.Defsym(name: "min_neg", value: request.DefsymAddress(-9223372036854775807 - 1)),
  ]
  for value in ["18446744073709551616", "99999999999999999999999999999999999999", "0x10000000000000000", "-18446744073709551616", "-0x10000000000000000"] {
    assert parse_failure([f"--defsym=overflow={value}"]) == f"-defsym: not a number: {value}", value
  }
}

test section_order_and_package_metadata {
  assert parsed(["--section-order", "EHDR =0x1000 .text %4096 !_end DATA"]).section_order == [
    request.OrderSection("EHDR"), request.OrderAddress(4096), request.OrderSection(".text"), request.OrderAlign(4096),
    request.OrderSymbol("_end"), request.OrderGroup("DATA"),
  ]
  assert parse_failure(["--section-order=.text EHDR"]) == "--section-order: EHDR must be the first section specifier: .text EHDR"
  assert parse_failure(["--section-order=@"]) == "--section-order: parse error: @"
  assert parsed(["--package-metadata=a%20b"]).package_metadata == bytes.from_text("a b")
  assert parse_failure(["--package-metadata=a%2"]) == "--package-metadata: invalid string: a%2"
}

test sysroot_rewrites_library_paths_and_defaults_fill_in {
  let wanted = parsed(["--sysroot=/root", "-L=/lib", "-L$SYSROOT/usr/lib", "-L/abs"])
  assert wanted.library_paths == ["/root/lib", "/root/usr/lib", "/abs"]
  assert parsed(["--separate-debug-file", "-o", "x"]).separate_debug_file == "x.dbg"
  assert parsed(["--separate-debug-file=y.dbg"]).separate_debug_file == "y.dbg"
  assert parsed(["-r", "--gc-sections", "-s"]).gc_sections == false
  assert parsed(["-r", "-s"]).strip == request.StripDebug
  assert parsed(["-q"]).discard_locals == false
  assert parsed(["--discard-none", "-X"]).discard_locals == true
  assert parsed(["-rpath", "a", "-R", "b", "--rpath=a"]).rpaths == ["a", "b"]
  assert parsed(["--discard-section=.x", "--discard-section=.y", "--no-discard-section=.x"]).discard_sections == [".y"]
}

test options_the_donor_ignores_change_nothing {
  let plain = parsed(["a.o", "-o", "out"])
  let ignored = [
    ["-plugin", "x.so"], ["-plugin-opt=O2"], ["--plugin-opt", "thin"], ["-EL"], ["-X"], ["--sort-common"], ["-O1"], ["-O", "2"],
    ["--threads=4"], ["--thread-count", "2"], ["--thread-count=2"], ["--no-threads"],
    ["-z", "combreloc"], ["-z", "common-page-size=4096"], ["--rpath-link=x"], ["--rpath-link", "x"],
    ["--sort-section=name"], ["-nostdlib"], ["--verbose"], ["--lto-O2"], ["--thinlto-jobs=2"], ["--no-demangle"], ["-fuse-ld=mold"],
    ["-mllvm", "-x"], ["--warn-once"], ["--fork"], ["--no-quick-exit"], ["--stats"], ["--be8"], ["--no-copy-dt-needed-entries"],
  ]
  for extra in ignored {
    assert parsed(extra + ["a.o", "-o", "out"]) == plain, extra.join(" ")
  }
}

test every_option_in_the_table_has_an_action {
  for spec in table.table() {
    var argv: List[Str] = []
    let dashed = if spec.name.starts_with("--") { spec.name } else if spec.name.byte_len() == 1 { f"-{spec.name}" } else { f"--{spec.name}" }
    if spec.form == table.Flag {
      argv = [dashed]
    } else if spec.form == table.Arg {
      argv = if spec.name.byte_len() == 1 { [dashed, "1"] } else { [f"{dashed}=1"] }
    } else if spec.form == table.Eq {
      argv = [f"--{spec.name}=1"]
    } else if spec.form == table.ZFlag {
      argv = ["-z", spec.name]
    } else if spec.form == table.ZArg {
      argv = ["-z", f"{spec.name}=1"]
    } else {
      argv = [f"{spec.name}1"]
    }
    let message = parse_failure(argv)
    # -b VALUE is a known option that the donor refuses with this message for every value.
    if spec.key != "--format" { assert !message.starts_with("unknown command line option"), f"{spec.name}: {message}" }
    assert !message.starts_with("internal error"), f"{spec.name}: {message}"
  }
}

test unknown_and_incomplete_options_are_refused {
  assert parse_failure(["--foo"]) == "unknown command line option: --foo"
  assert parse_failure(["-j"]) == "unknown command line option: -j"
  assert parse_failure(["-foo"]) == "-auxiliary may not be used without -shared"
  assert parse_failure(["-"]) == "unknown command line option: -"
  assert parse_failure(["-o"]) == "option -o: argument missing"
  assert parse_failure(["a.o", "--entry"]) == "option --entry: argument missing"
  assert parse_failure(["-L"]) == "option -L: argument missing"
  assert parse_failure(["--hash-style=weird"]) == "invalid --hash-style argument: weird"
  assert parse_failure(["--build-id=0xabc"]) == "invalid build-id: 0xabc"
  assert parse_failure(["--build-id=nonsense"]) == "invalid --build-id argument: nonsense"
  assert parse_failure(["--icf=some"]) == "unknown --icf argument: some"
  assert parse_failure(["--unresolved-symbols=bogus"]) == "unknown --unresolved-symbols argument: bogus"
  assert parse_failure(["--filter=x"]) == "-filter may not be used without -shared"
  assert parse_failure(["--auxiliary=x", "-shared"]) == ""
  assert parse_failure(["-s", "--emit-relocs"]) == "--strip-all may not be used with --emit-relocs"
  assert parse_failure(["-m", "elf_i386"]) == "unsupported: -m elf_i386"
  assert parse_failure(["-run", "ld"]) == "unsupported: --run"
  assert parse_failure(["-b", "binary"]) != ""
  assert parse_failure(["--oformat=elf"]) == "--oformat: elf is not supported"
}

test version_and_help_options {
  match arguments.parse(["--version"])? {
    arguments.ShowVersion(lines) => assert lines == ["mold 3.1.0 (8293c8b8f50c0fddb35cfb02ec1af445732841c0; compatible with GNU ld)"]
    else => assert false
  }
  match arguments.parse(["-v"])? {
    arguments.ShowVersion(lines) => assert lines.len() == 1 and lines[0].starts_with("mold ")
    else => assert false
  }
  match arguments.parse(["-V", "-static"])? {
    arguments.ShowVersion(lines) => assert lines.len() == 1 and "Supported emulations:" in lines[0] and "elf_x86_64" in lines[0]
    else => assert false
  }
  match arguments.parse(["-v", "a.o"])? {
    arguments.Link(wanted, announce) => {
      assert announce.len() == 1 and announce[0].starts_with("mold ")
      assert wanted.inputs == [request.File("a.o")]
    }
    else => assert false
  }
  match arguments.parse(["--help"])? {
    arguments.ShowHelp(lines) => assert lines.len() == 1 and lines[0].starts_with("Usage: ")
    else => assert false
  }
  assert parsed(["--color-diagnostics=always"]).color_diagnostics
  assert parsed(["--color-diagnostics=always", "--no-color-diagnostics"]).color_diagnostics == false
  assert parsed(["--color-diagnostics=never"]).color_diagnostics == false
}

test machine_selects_the_processor {
  assert parsed(["-m", "elf_x86_64"]).machine == request.Amd64
  assert parsed(["-maarch64linux"]).machine == request.Arm64
  assert parsed(["-static", "-m", "aarch64elf", "-o", "x", "a.o"]).machine == request.Arm64
}

test a_plain_static_link_is_let_through {
  assert refused_option(["-m", "elf_x86_64", "-static", "-o", "out", "a.o"]) == ""
  assert refused_option(["a.o"]) == ""
  assert refused_option(["-r", "-o", "out.o", "a.o"]) == ""
  assert refused_option(["-r", "--wrap=x", "a.o"]) == ""
  assert refused_option(["-r", "-S", "a.o"]) == ""
  assert refused_option(["-r", "-s", "a.o"]) == ""
  assert refused_option(["-r", "--build-id", "a.o"]) == ""
  assert refused_option(["--package-metadata=x", "a.o"]) == ""
  assert refused_option(["-static", "--separate-debug-file", "-o", "out", "a.o"]) == ""
  assert refused_option(["-r", "--separate-debug-file", "a.o"]) == "-r with --separate-debug-file"
  assert refused_option(["-r", "--gc-sections", "a.o"]) == ""
  assert refused_option(["-q", "a.o"]) == ""
  assert refused_option(["-static", "-Bsymbolic", "-z", "relro", "-z", "now", "--hash-style=gnu", "--eh-frame-hdr", "-z", "noexecstack", "--as-needed", "-L", "x", "--no-relax", "--fatal-warnings", "-X", "--no-warnings"]) == ""
  assert refused_option(["-static", "-z", "ibt", "-z", "shstk", "-z", "force-bti", "-z", "pac-plt", "-z", "gcs=always", "-z", "cet-report=error", "-z", "bti-report=warning", "-z", "gcs-report=warning", "-z", "x86-64-v3", "a.o"]) == ""
  assert refused_option(["-r", "-z", "ibt", "a.o"]) == "-z ibt"
  assert refused_option(["-r", "-z", "gcs=always", "a.o"]) == "-z gcs"
  assert refused_option(["-r", "-z", "gcs-report-dynamic=warning", "a.o"]) == "-z gcs-report-dynamic"
  assert refused_option(["-static", "-pie", "-z", "force-bti", "a.o"]) == "-z force-bti"
  assert refused_option(["-static", "-pie", "-z", "x86-64-v3", "a.o"]) == "-z x86-64-v"
  assert refused_option(["-static", "-z", "cet-report=none", "-z", "bti-report=none", "-z", "gcs-report=none", "a.o"]) == ""
  assert refused_option(["-static", "-pie", "-Bsymbolic", "a.o"]) == ""
  assert refused_option(["-r", "-Bsymbolic", "a.o"]) == ""
  assert refused_option(["--dynamic-list-data", "a.o"]) == ""
  assert refused_option(["--start-stop", "a.o"]) == ""
  assert refused_option(["-z", "start-stop-visibility=protected", "a.o"]) == ""
  assert refused_option(["-pie", "--pack-dyn-relocs=relr", "a.o"]) == ""
  assert refused_option(["-pie", "-z", "pack-relative-relocs", "a.o"]) == ""
  assert refused_option(["-pie", "--use-android-relr-tags", "a.o"]) == ""
  assert refused_option(["--section-start=.x=0x1", "a.o"]) == ""
}

test every_field_that_nothing_honors_yet_is_refused_by_name {
  let cases = [
    ["-soname", "x"],
    ["--relocatable-merge-sections"],
    ["--no-allow-shlib-undefined"],
    ["-rpath", "x"],
    ["--disable-new-dtags"],
    ["--exclude-libs=ALL"],
    ["--no-apply-dynamic-relocs"],
    ["--compact-debug"],
    ["-z", "nodelete"],
    ["-z", "rewrite-endbr"],
    ["-z", "dynamic-undefined-weak"],
    ["-z", "gcs-report-dynamic=warning"],
  ]
  for argv in cases {
    let option = refused_option(argv)
    assert option != "", f"{argv.join(" ")} is accepted and does nothing"
    assert !option.starts_with("unsupported"), option
  }
  assert refused_option(["-pie"]) == ""
  assert refused_option(["-shared", "--filter=x", "-F", "x", "--audit=x", "--depaudit=x", "--auxiliary=x", "-z", "origin", "-z", "nodefaultlib", "-z", "global", "-z", "initfirst", "-z", "interpose", "-z", "nodump", "-z", "nocopyreloc", "-z", "rodynamic", "a.o"]) == ""
  assert refused_option(["--allow-shlib-undefined", "-l", "c", "a.o"]) == ""
  assert refused_option(["-I", "/lib/ld.so", "a.o"]) == ""
  assert refused_option(["-s"]) == ""
  assert refused_option(["--init=x", "--fini=y", "--undefined-glob=z", "--require-defined=r", "--wrap=w", "--allow-multiple-definition", "--unresolved-symbols=ignore-all", "--warn-unresolved-symbols", "--noinhibit-exec", "a.o"]) == ""
  assert refused_option(["-S"]) == ""
  assert refused_option(["--gc-sections", "--print-gc-sections"]) == ""
  assert refused_option(["--gdb-index"]) == ""
  assert refused_option(["-u", "x", "--defsym=a=1"]) == ""
  assert refused_option(["-l", "c"]) == ""
  assert refused_option(["-shared", "-z", "nodlopen"]) == ""
}

test segment_shape_options_are_honored {
  for argv in [
    ["--error-rwx-segments"], ["--spare-program-headers=1"], ["-N"], ["-n"], ["--nmagic"],
    ["--oformat=binary"], ["--no-rosegment"], ["--execute-only"],
    ["-z", "execstack"], ["-z", "execstack-if-needed"], ["-z", "max-page-size=4096"],
    ["-z", "separate-code"], ["-z", "separate-loadable-segments"], ["-z", "noseparate-code"],
    ["-z", "stack-size=4096"],
  ] {
    assert refused_option(argv) == "", argv.join(" ")
  }
  assert parsed(["-C", "d"]).directory == "d"
  assert parsed(["--chroot=/root"]).chroot == "/root"
  assert parsed(["--chroot=/root", "-Map=m.map"]).map == request.ToFile("/root/m.map")
  assert parsed(["--chroot=/root", "--dependency-file=dep"]).dependency_file == request.ToFile("/root/dep")
  assert parsed(["--repro"]).repro
  assert parsed(["-N"]).omagic
  assert parsed(["-n"]).nmagic
  assert parsed(["--nmagic"]).nmagic
  assert parsed(["--oformat=binary"]).strip == request.StripAll
  assert parsed(["--spare-program-headers=3"]).spare_program_headers == 3
  assert parsed(["-z", "stack-size=0x900000"]).z_stack_size == 9437184
}

test a_static_pie_honors_what_it_implements_and_refuses_the_rest {
  assert refused_option(["-static", "-pie", "--no-dynamic-linker", "-z", "text", "-z", "now", "-z", "relro", "-Bsymbolic", "--hash-style=gnu", "--spare-dynamic-tags=1"]) == ""
  assert refused_option(["-static", "-pie", "-z", "norelro"]) == "-z norelro"
  assert refused_option(["-pie", "--spare-dynamic-tags=1"]) == "--spare-dynamic-tags"
  assert refused_option(["-static", "--spare-dynamic-tags=1"]) == "--spare-dynamic-tags"
}

test options_that_matter_only_to_other_output_kinds_are_refused_there {
  assert refused_option(["-pie", "-z", "now"]) == ""
  assert refused_option(["-static", "-z", "now", "-z", "relro", "--hash-style=gnu"]) == ""
  let other = request.Request(inputs: [], limits: request.Limits(), z_relro: true)
  assert link.refuse_unimplemented(other) is Ok(_)
  let dynamic = request.Request(inputs: [], limits: request.Limits(), z_relro: true, output_kind: request.Pie)
  assert link.refuse_unimplemented(dynamic) is Ok(_)
  let norelro = request.Request(inputs: [], limits: request.Limits(), z_relro: false, output_kind: request.Shared)
  assert link.refuse_unimplemented(norelro) is Err(_)
}
