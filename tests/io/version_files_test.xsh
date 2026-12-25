use src.contracts.failure
use src.contracts.request
use src.io.scripts
use src.io.version_files

proc write_text(path: Path, text: Str) {
  path.parent().mkdir()?
  path.write(bytes.from_text(text))?
}

pure ask() -> request.Request {
  request.Request(inputs: [], limits: request.Limits())
}

test reads_command_line_scripts_then_version_blocks_in_input_order {
  tempdir dir {
    write_text(dir / "b.ver", "V2 { local: *; };")
    write_text(dir / "c.ver", "V3 { foo*; };")
    let blocks = [
      scripts.VersionBlock(text: "\nV4 { bar; };", script: "s.ld", line: 2),
    ]
    let wanted = {...ask(), version_scripts: [f"{dir}/b.ver", f"{dir}/c.ver"]}
    match version_files.read(wanted, blocks) {
      Ok(sources) => {
        assert [script.source for script in sources.scripts] == [f"{dir}/b.ver", f"{dir}/c.ver", "s.ld"]
        assert [script.versions.len() for script in sources.scripts] == [1, 1, 1]
        assert [script.versions[0].name for script in sources.scripts] == ["V2", "V3", "V4"]
      }
      Err(problem) => assert false, problem.message
    }
  }
}

test searches_library_paths_for_a_version_script {
  tempdir dir {
    write_text(dir / "inc/a.ver", "ver_x { global: *; };")
    let wanted = {...ask(), library_paths: [f"{dir}/inc"], version_scripts: ["a.ver"]}
    match version_files.read(wanted, []) {
      Ok(sources) => assert sources.scripts[0].versions[0].name == "ver_x"
      Err(problem) => assert false, problem.message
    }
  }
}

test reads_dynamic_list_files_and_patterns {
  tempdir dir {
    write_text(dir / "d.list", "{ foo; bar*; };")
    let wanted = {...ask(), dynamic_list: [request.DynamicFile(f"{dir}/d.list"), request.DynamicPattern("baz")]}
    match version_files.read(wanted, []) {
      Ok(sources) => {
        assert [listing.source for listing in sources.lists] == [f"{dir}/d.list", "<command line>"]
        assert [entry.text for entry in sources.lists[0].patterns] == ["foo", "bar*"]
        assert [entry.text for entry in sources.lists[1].patterns] == ["baz"]
      }
      Err(problem) => assert false, problem.message
    }
  }
}

test a_missing_version_script_fails_by_name {
  tempdir dir {
    let wanted = {...ask(), version_scripts: ["missing.ver"]}
    match version_files.read(wanted, []) {
      Ok(_) => assert false, "read a missing script"
      Err(failure.LinkError.Io {message, ..}) => assert message == "--version-script: file not found: missing.ver"
      Err(other) => assert false, other.message
    }
  }
}
