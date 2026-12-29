use src.contracts.failure
use src.contracts.request
use src.io.inputs

proc found(directories: List[Str], name: Str, is_static: Bool) -> Str {
  match inputs.find_library(directories, name, is_static) {
    Ok(path) => path
    Err(problem) => f"error: {problem.message}"
  }
}

test libraries_are_searched_in_directory_order_and_a_shared_one_comes_first {
  tempdir dir {
    let one = fp"{dir}/one"
    let two = fp"{dir}/two"
    one.mkdir()?
    two.mkdir()?
    fp"{two}/libx.a".write("")?
    fp"{two}/liby.so".write("")?
    fp"{two}/liby.a".write("")?
    fp"{two}/exact.o".write("")?
    let paths = [f"{one}", f"{two}"]
    assert found(paths, "x", false) == f"{two}/libx.a"
    assert found(paths, "y", false) == f"{two}/liby.so"
    assert found(paths, "y", true) == f"{two}/liby.a"
    assert found(paths, ":exact.o", false) == f"{two}/exact.o"
    assert found(paths, "absent", false) == "error: library not found: absent"
    assert found(paths, ":gone.o", true) == "error: library not found: :gone.o"
    fp"{one}/libx.a".write("")?
    assert found(paths, "x", false) == f"{one}/libx.a"
  }
}

test captures_are_kept_only_for_a_repro_archive {
  tempdir dir {
    let path = f"{dir}/a.o"
    fp"{path}".write(bytes.from_text("!<arch>\n"))?
    let asked = request.Request(inputs: [request.File(path)], limits: request.Limits())
    let loaded = inputs.load_all(asked)?
    assert loaded.sources.len() == 1
    assert loaded.captures.is_empty()
    let repro = inputs.load_all({...asked, repro: true})?
    assert repro.captures.len() == 1
    assert repro.captures[0].data == b"!<arch>\n"
  }
}

test a_directory_is_not_a_library {
  tempdir dir {
    fp"{dir}/libz.a".mkdir()?
    assert found([f"{dir}"], "z", true) == "error: library not found: z"
  }
}
