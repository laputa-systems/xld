use src.contracts.failure
use src.contracts.request
use src.io.inputs
use src.io.scripts
use src.report.diagnostics
use src.script.expr
use src.script.parse

# The contents do not matter to reading: only the first bytes tell what kind of file this is.
const OBJECT = b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x3e\x00"
const OBJECT_ARM = b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\xb7\x00"
const SHARED = b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x03\x00\x3e\x00"
const ARCHIVE = b"!<arch>\n"

pure ask(inputs: List[request.Input]) -> request.Request {
  request.Request(inputs: inputs, limits: request.Limits())
}

pure with_paths(inputs: List[request.Input], paths: List[Str]) -> request.Request {
  {...ask(inputs), library_paths: paths}
}

# The names of the files read, without the directory they are in.
proc read(dir: Path, wanted: request.Request) -> List[Str] {
  let prefix = dir.display().byte_len()
  match inputs.load_all(wanted) {
    Ok(loaded) => [source.name.byte_slice(prefix) for source in loaded.sources]
    Err(problem) => [f"error: {problem.message}"]
  }
}

proc write(path: Path, data: Bytes) {
  path.parent().mkdir()?
  path.write(data)?
}

proc write_text(path: Path, text: Str) {
  write(path, bytes.from_text(text))
}

# What a failed read is, as a kind and a message that carries no directory.
proc failure_of(dir: Path, wanted: request.Request) -> Str {
  let prefix = dir.display().byte_len()
  match inputs.load_all(wanted) {
    Ok(_) => "read"
    Err(failure.LinkError.Unsupported {feature: feature, ..}) => f"unsupported {feature}"
    Err(failure.LinkError.Malformed {message: message, ..}) => "malformed " + strip(message, dir)
    Err(failure.LinkError.Limit {limit: limit, ..}) => f"limit {limit}"
    Err(failure.LinkError.Io {message: message, ..}) => "io " + strip(message, dir)
    Err(failure.LinkError.Usage {message: message}) => "usage " + strip(message, dir)
    Err(other) => "other: " + other.message
  }
}

pure strip(message: Str, dir: Path) -> Str {
  message.replace(dir.display(), with: "")
}

test a_script_input_names_its_files_beside_itself {
  tempdir dir {
    write(dir / "lib/a.o", OBJECT)
    write(dir / "lib/b.o", OBJECT)
    write_text(dir / "lib/s.ld", "OUTPUT_FORMAT(elf64-x86-64)\nGROUP(a.o)\nINPUT(\"b.o\")\n")
    let wanted = ask([request.File(f"{dir}/lib/s.ld")])
    assert read(dir, wanted) == ["/lib/a.o", "/lib/b.o"]
    assert read(dir, ask([request.Script(f"{dir}/lib/s.ld")])) == ["/lib/a.o", "/lib/b.o"]
  }
}

test a_script_is_read_in_place_between_the_files_around_it {
  tempdir dir {
    write(dir / "a.o", OBJECT)
    write(dir / "b.o", OBJECT)
    write(dir / "c.o", OBJECT)
    write_text(dir / "s.ld", "GROUP(b.o)")
    let wanted = ask([request.File(f"{dir}/a.o"), request.File(f"{dir}/s.ld"), request.File(f"{dir}/c.o")])
    assert read(dir, wanted) == ["/a.o", "/b.o", "/c.o"]
  }
}

test a_name_not_beside_the_script_is_looked_up_as_given_and_then_in_the_library_paths {
  tempdir dir {
    write(dir / "inc/a.o", OBJECT)
    write(dir / "other/b.o", OBJECT)
    write_text(dir / "s.ld", "INPUT(a.o b.o)")
    let wanted = with_paths([request.File(f"{dir}/s.ld")], [f"{dir}/inc", f"{dir}/other"])
    assert read(dir, wanted) == ["/inc/a.o", "/other/b.o"]
    write(dir / "b.o", OBJECT)
    assert read(dir, wanted) == ["/inc/a.o", "/b.o"]
  }
}

test an_absolute_name_is_a_library_path_entry_without_the_slash_when_the_script_is_outside_the_sysroot {
  tempdir dir {
    write(dir / "root/lib/x.o", OBJECT)
    write_text(dir / "s.ld", "INPUT(/lib/x.o)")
    let wanted = {...with_paths([request.File(f"{dir}/s.ld")], [f"{dir}/root"]), sysroot: f"{dir}/sys"}
    assert read(dir, wanted) == ["/root/lib/x.o"]
  }
}

test absolute_names_and_equals_names_follow_the_sysroot {
  tempdir dir {
    write(dir / "sys/lib/x.o", OBJECT)
    write(dir / "sys/lib/y.o", OBJECT)
    write_text(dir / "sys/lib/s.ld", "INPUT(/lib/x.o =/lib/y.o)")
    let wanted = {...ask([request.File(f"{dir}/sys/lib/s.ld")]), sysroot: f"{dir}/sys"}
    assert read(dir, wanted) == ["/sys/lib/x.o", "/sys/lib/y.o"]
    # `=NAME` reaches into the sysroot from a script outside it.
    write_text(dir / "out.ld", "INPUT(=/lib/y.o)")
    assert read(dir, {...wanted, inputs: [request.File(f"{dir}/out.ld")]}) == ["/sys/lib/y.o"]
  }
}

test a_script_that_is_a_symlink_out_of_the_sysroot_is_judged_where_it_is_found {
  tempdir dir {
    write(dir / "sys/lib/x.o", OBJECT)
    write_text(dir / "backing.ld", "INPUT(/lib/x.o)")
    fp"{dir}/sys/lib/s.ld".symlink(to: fp"{dir}/backing.ld")?
    let wanted = {...ask([request.File(f"{dir}/sys/lib/s.ld")]), sysroot: f"{dir}/sys"}
    assert read(dir, wanted) == ["/sys/lib/x.o"]
  }
}

test an_absolute_name_without_a_sysroot_is_opened_as_it_is_and_never_searched {
  tempdir dir {
    write(dir / "x.o", OBJECT)
    write(dir / "lib/gone/x.o", OBJECT)
    write_text(dir / "s.ld", f"INPUT({dir}/x.o)")
    assert read(dir, ask([request.File(f"{dir}/s.ld")])) == ["/x.o"]
    write_text(dir / "t.ld", "INPUT(/no/such/dir/y.o)")
    assert failure_of(dir, with_paths([request.File(f"{dir}/t.ld")], [f"{dir}/lib"])) == "io cannot open /no/such/dir/y.o: " + missing()
  }
}

# The text the host gives for a missing file, taken from a read of one.
proc missing() -> Str {
  match fp"/no/such/dir/y.o".read_bytes() {
    Ok(_) => ""
    Err(problem) => diagnostics.reason(problem.message)
  }
}

test a_missing_sysroot_file_does_not_fall_back_to_the_host_copy {
  tempdir dir {
    write(dir / "host/x.o", OBJECT)
    write(dir / "sys/keep", OBJECT)
    write_text(dir / "sys/s.ld", f"INPUT({dir}/host/x.o)")
    let wanted = {...ask([request.File(f"{dir}/sys/s.ld")]), sysroot: f"{dir}/sys"}
    let message = failure_of(dir, wanted)
    assert message.starts_with("io cannot open /sys/")
    assert "/host/x.o" in message
  }
}

test a_name_that_is_nowhere_fails_with_the_script_and_line {
  tempdir dir {
    write_text(dir / "s.ld", "\n\nINPUT(\n  nowhere.o)\n")
    let wanted = ask([request.File(f"{dir}/s.ld")])
    assert failure_of(dir, wanted) == "malformed /s.ld:4: library not found: nowhere.o"
  }
}

test minus_l_in_a_script_searches_the_library_paths_and_takes_a_shared_name_first {
  tempdir dir {
    write(dir / "one/libfoo.a", ARCHIVE)
    write_text(dir / "one/libbar.so", "GROUP(-lfoo)")
    write(dir / "one/libbar.a", ARCHIVE)
    write_text(dir / "s.ld", "INPUT(-lbar)")
    let wanted = with_paths([request.File(f"{dir}/s.ld")], [f"{dir}/one"])
    assert read(dir, wanted) == ["/one/libfoo.a"]
    # The script `-lbar` names is found, and the `-lfoo` inside it is not.
    write_text(dir / "two/libbar.so", "GROUP(-lfoo)")
    assert failure_of(dir, with_paths([request.File(f"{dir}/s.ld")], [f"{dir}/two"])) == "usage library not found: foo"
  }
}

test a_library_found_by_minus_l_may_be_a_script_like_glibcs_libc_so {
  tempdir dir {
    write(dir / "lib/libc.so.6", SHARED)
    write(dir / "lib/libc_nonshared.a", ARCHIVE)
    write(dir / "lib/libc.a", ARCHIVE)
    write_text(dir / "lib/libc.so", "/* GNU ld script */\nOUTPUT_FORMAT(elf64-x86-64)\nGROUP ( /lib/libc.so.6 /lib/libc_nonshared.a  AS_NEEDED ( /lib/ld-linux-x86-64.so.2 ) )\n")
    let wanted = {...with_paths([request.Library("c")], [f"{dir}/lib"]), sysroot: f"{dir}", output_kind: request.Relocatable}
    # The script's shared object stays refused by name when the output cannot link one...
    assert failure_of(dir, wanted) == "unsupported shared object as input"
    # ...and `-static` takes libc.a instead of the script, so no shared object is read.
    let fixed = {...wanted, inputs: [request.State(request.StaticLinking(true)), request.Library("c")]}
    assert read(dir, fixed) == ["/lib/libc.a"]
    # A static read of the script itself meets the shared object it names, as the donor does.
    let named = {...wanted, inputs: [request.State(request.StaticLinking(true)), request.File(f"{dir}/lib/libc.so")]}
    assert failure_of(dir, named) == "usage /lib/libc.so.6: attempted static link of a dynamic object"
  }
}

test a_shared_object_in_as_needed_is_refused_all_the_same {
  tempdir dir {
    write(dir / "libB.so", SHARED)
    write_text(dir / "libscript.a", f"GROUP(AS_NEEDED({dir}/libB.so))")
    let wanted = {...with_paths([request.Library("script")], [f"{dir}"]), output_kind: request.Relocatable}
    assert failure_of(dir, wanted) == "unsupported shared object as input"
    let fixed = {...wanted, inputs: [request.State(request.StaticLinking(true)), request.Library("script")]}
    assert failure_of(dir, fixed) == "usage /libB.so: attempted static link of a dynamic object"
  }
}

test reader_state_applies_to_the_files_a_script_names {
  tempdir dir {
    write(dir / "libx.a", ARCHIVE)
    write_text(dir / "s.ld", "INPUT(libx.a)")
    let wanted = ask([
      request.State(request.WholeArchive(true)), request.State(request.StartLib), request.File(f"{dir}/s.ld"),
    ])
    match inputs.load_all(wanted) {
      Ok(loaded) => {
        assert loaded.sources.len() == 1
        assert loaded.sources[0].whole
        assert loaded.sources[0].lazy
      }
      Err(problem) => assert false, problem.message
    }
  }
}

test scripts_may_name_scripts {
  tempdir dir {
    write(dir / "a.o", OBJECT)
    write_text(dir / "inner.ld", "INPUT(a.o)")
    write_text(dir / "outer.ld", "GROUP(inner.ld inner.ld)")
    assert read(dir, ask([request.File(f"{dir}/outer.ld")])) == ["/a.o", "/a.o"]
  }
}

test a_script_that_names_itself_is_bounded {
  tempdir dir {
    write_text(dir / "loop.ld", f"INPUT({dir}/loop.ld)")
    assert failure_of(dir, ask([request.File(f"{dir}/loop.ld")])) == "limit script_depth"
    # Two names at each level give 2^depth reads unless the number of scripts is bounded too.
    write_text(dir / "fan.ld", f"INPUT({dir}/fan.ld {dir}/fan.ld)")
    assert failure_of(dir, ask([request.File(f"{dir}/fan.ld")])) == "limit script_depth"
  }
}

test a_file_that_is_neither_an_object_an_archive_nor_a_script_is_an_unknown_file_type {
  tempdir dir {
    write(dir / "empty.o", b"")
    write(dir / "binary", b"\x00\x01\x02\x03\x04\x05")
    write(dir / "short", b"abc")
    assert failure_of(dir, ask([request.File(f"{dir}/empty.o")])) == "malformed /empty.o: malformed: unknown file type"
    assert failure_of(dir, ask([request.File(f"{dir}/binary")])) == "malformed /binary: malformed: unknown file type"
    assert failure_of(dir, ask([request.File(f"{dir}/short")])) == "malformed /short: malformed: unknown file type"
    write_text(dir / "s.ld", "INPUT(binary)")
    assert failure_of(dir, ask([request.File(f"{dir}/s.ld")])) == "malformed /binary: malformed: unknown file type"
  }
}

test llvm_bitcode_is_refused_by_name {
  tempdir dir {
    write(dir / "x.bc", b"BC\xc0\xde\x35\x14\x00\x00")
    assert failure_of(dir, ask([request.File(f"{dir}/x.bc")])) == "unsupported LTO object"
  }
}

test a_shared_object_is_refused_by_name_where_the_output_cannot_link_one_and_a_truncated_object_is_left_to_the_reader {
  tempdir dir {
    write(dir / "x.so", SHARED)
    write(dir / "t.o", b"\x7fELF\x02")
    assert failure_of(dir, {...ask([request.File(f"{dir}/x.so")]), output_kind: request.Relocatable}) == "unsupported shared object as input"
    assert failure_of(dir, {...ask([request.File(f"{dir}/x.so")]), output_kind: request.StaticPie}) == "unsupported shared object as input"
    assert read(dir, ask([request.File(f"{dir}/t.o")])) == ["/t.o"]
  }
}

test an_object_of_another_machine_is_skipped_while_a_script_searches_for_a_name {
  tempdir dir {
    write(dir / "s/a.o", OBJECT_ARM)
    write(dir / "inc/a.o", OBJECT)
    write_text(dir / "s/s.ld", "INPUT(a.o)")
    let wanted = {...with_paths([request.File(f"{dir}/s/s.ld")], [f"{dir}/inc"]), machine: request.Amd64}
    assert read(dir, wanted) == ["/inc/a.o"]
    # Without a machine to compare with, the file beside the script wins.
    assert read(dir, {...wanted, machine: null}) == ["/s/a.o"]
    assert read(dir, {...wanted, machine: request.Arm64}) == ["/s/a.o"]
  }
}

test assignments_provides_and_version_blocks_are_kept_as_typed_values {
  tempdir dir {
    write(dir / "a.o", OBJECT)
    write_text(dir / "s.ld", "INPUT(a.o)\nbar = foo;\nbaz = 4096;\nPROVIDE(start = 16 + 4);\nPROVIDE_HIDDEN(stop = ADDR(.text));\nVERSION { v1 { global: f; }; }\n")
    match inputs.load_all(ask([request.File(f"{dir}/s.ld")])) {
      Ok(loaded) => {
        assert loaded.sources.len() == 1
        assert [item.name for item in loaded.assignments] == ["bar", "baz"]
        assert loaded.assignments[0].value == parse.Symbol("foo")
        assert loaded.assignments[1].value == parse.Number(4096)
        assert [item.line for item in loaded.assignments] == [2, 3]
        assert [item.name for item in loaded.provides] == ["start", "stop"]
        assert [item.hidden for item in loaded.provides] == [false, true]
        assert [item.line for item in loaded.provides] == [4, 5]
        assert loaded.versions.len() == 1
        assert "v1 { global: f; }" in loaded.versions[0].text
        assert loaded.versions[0].line == 6
        assert loaded.provides[0].script == f"{dir}/s.ld"
      }
      Err(problem) => assert false, problem.message
    }
  }
}

test what_no_unit_applies_yet_is_refused_by_name_when_linking {
  tempdir dir {
    write(dir / "a.o", OBJECT)
    write_text(dir / "provide.ld", "INPUT(a.o)\nPROVIDE(x = 1);")
    match inputs.load(ask([request.File(f"{dir}/provide.ld")])) {
      Ok(items) => assert items.len() == 1
      Err(problem) => assert false, problem.message
    }
    write_text(dir / "version.ld", "INPUT(a.o)\nVERSION { v { global: f; }; }")
    match inputs.load(ask([request.File(f"{dir}/version.ld")])) {
      Ok(items) => assert items.len() == 1
      Err(other) => assert false, other.message
    }
  }
}

test script_assignments_are_defsyms_after_the_command_line {
  tempdir dir {
    write(dir / "a.o", OBJECT)
    write_text(dir / "s.ld", "INPUT(a.o)\nbar = foo;\nbaz = 4096;\n")
    match inputs.load(ask([request.File(f"{dir}/s.ld")])) {
      Ok(sources) => assert sources.len() == 1
      Err(problem) => assert false, problem.message
    }
    match inputs.load_all(ask([request.File(f"{dir}/s.ld")])) {
      Ok(loaded) => assert scripts.defsyms(loaded.assignments) == [
        request.Defsym(name: "bar", value: request.DefsymSymbol("foo")),
        request.Defsym(name: "baz", value: request.DefsymAddress(4096)),
      ]
      Err(problem) => assert false, problem.message
    }
  }
}

test provide_fails_with_minus_r_as_in_the_donor {
  tempdir dir {
    write_text(dir / "s.ld", "\nPROVIDE_HIDDEN(x = 1);")
    let wanted = {...ask([request.File(f"{dir}/s.ld")]), output_kind: request.Relocatable}
    assert failure_of(dir, wanted) == "malformed /s.ld:2: not supported with -r"
    write_text(dir / "p.ld", "PROVIDE(x = 1);")
    assert failure_of(dir, {...wanted, inputs: [request.File(f"{dir}/p.ld")]}) == "malformed /p.ld:1: not supported with -r"
  }
}

test commands_the_donor_does_not_read_are_refused_by_name {
  tempdir dir {
    for {text, feature} in [
      {text: "ENTRY(_start)", feature: "ENTRY"},
      {text: "OUTPUT_ARCH(i386)", feature: "OUTPUT_ARCH"},
      {text: "OUTPUT(a.out)", feature: "OUTPUT"},
      {text: "SEARCH_DIR(/x)", feature: "SEARCH_DIR"},
      {text: "EXTERN(x)", feature: "EXTERN"},
      {text: "SECTIONS { }", feature: "SECTIONS"},
      {text: "MEMORY { }", feature: "MEMORY"},
      {text: "INCLUDE other.ld", feature: "INCLUDE"},
    ] {
      write_text(dir / "s.ld", text)
      assert failure_of(dir, ask([request.File(f"{dir}/s.ld")])) == f"unsupported {feature}"
    }
  }
}

test a_broken_script_fails_with_its_name_and_line {
  tempdir dir {
    write_text(dir / "s.ld", "\nGROUP(a.o")
    assert failure_of(dir, ask([request.File(f"{dir}/s.ld")])) == "malformed /s.ld:2: expected ')', but got EOF"
    write_text(dir / "t.ld", "VERSION { ver_x /*")
    assert failure_of(dir, ask([request.File(f"{dir}/t.ld")])).starts_with("malformed /t.ld:")
    write_text(dir / "u.ld", "FROBNICATE(x)")
    assert failure_of(dir, ask([request.File(f"{dir}/u.ld")])) == "malformed /u.ld:1: unknown linker script token FROBNICATE"
  }
}

test scripts_and_their_files_count_against_the_input_limit {
  tempdir dir {
    write(dir / "a.o", OBJECT)
    write_text(dir / "s.ld", "INPUT(a.o a.o a.o)")
    let tight = {...ask([request.File(f"{dir}/s.ld")]), limits: request.Limits(input_bytes: 60)}
    assert failure_of(dir, tight) == "limit input_bytes"
  }
}

test a_name_may_come_from_inside_a_directory_beside_the_script_without_dots {
  tempdir dir {
    write(dir / "lib/sub/a.o", OBJECT)
    write(dir / "lib/b.o", OBJECT)
    write_text(dir / "lib/s.ld", "INPUT(sub/../sub/a.o ./b.o)")
    assert read(dir, ask([request.File(f"{dir}/lib/s.ld")])) == ["/lib/sub/a.o", "/lib/b.o"]
  }
}

test scripts_are_read_the_same_way_every_time {
  tempdir dir {
    write(dir / "a.o", OBJECT)
    write(dir / "b.o", OBJECT)
    write_text(dir / "s.ld", "GROUP(b.o a.o AS_NEEDED(a.o))")
    let wanted = ask([request.File(f"{dir}/s.ld")])
    assert read(dir, wanted) == read(dir, wanted)
    assert read(dir, wanted) == ["/b.o", "/a.o", "/a.o"]
  }
}

test the_files_a_script_names_keep_as_needed_in_the_typed_contents {
  tempdir dir {
    write(dir / "a.o", OBJECT)
    write(dir / "b.o", OBJECT)
    let found = scripts.read(f"{dir}/s.ld", b"INPUT(a.o AS_NEEDED(b.o) -lc)", ask([]))
    match found {
      Ok(contents) => {
        assert [item.as_needed for item in contents.files] == [false, true, false]
        assert contents.files[0].target == scripts.Opened(f"{dir}/a.o")
        assert contents.files[1].target == scripts.Opened(f"{dir}/b.o")
        assert contents.files[2].target == scripts.Searched("c")
      }
      Err(problem) => assert false, problem.message
    }
  }
}
