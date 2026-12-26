use src.io.repro

test response_rebuilds_the_working_directory_and_arguments {
  assert repro.response(["-r", "-o", "out.o", "--repro", "a.o"], "/tmp/work") ==
    "-C\n\"tmp/work\"\n--chroot ../..\n\"-r\"\n\"-o\"\n\"out.o\"\n\"a.o\"\n"
  assert repro.response(["with space", "a\"b", "c\\d"], "/") == "-C\n\"\"\n\"with space\"\n\"a\\\"b\"\n\"c\\\\d\"\n"
}

test archive_is_pax_tar_with_sorted_unique_files {
  let captures = [
    repro.Capture(name: "b.o", data: b"BB"),
    repro.Capture(name: "a.o", data: b"AA"),
    repro.Capture(name: "a.o", data: b"dup"),
  ]
  match repro.pack("out/exe", ["-o", "exe"], "/work", captures) {
    Ok(data) => {
      assert data.len() % 512 == 0
      assert data.find(b"path=exe.repro/work/a.o\n") != null
      assert data.find(b"path=exe.repro/work/b.o\n") != null
      assert data.find(b"path=exe.repro/response.txt\n") != null
      assert data.find(b"path=exe.repro/version.txt\n") != null
      assert data.find(b"dup") == null
      assert data.find(b"mold 3.1.0") != null
      assert data.find(b"AA") != null
    }
    Err(problem) => assert false, problem.message
  }
}

test write_archive_writes_the_tar_beside_the_output {
  tempdir dir {
    let output = f"{dir}/out"
    match repro.write_archive(output, "", ["-o", output], [repro.Capture(name: "a.o", data: b"AA")]) {
      Ok(_) => ()
      Err(problem) => assert false, problem.message
    }
    let archive = fp"{output}.repro.tar"
    assert archive.exists()?
    assert archive.read_bytes()?.len() % 512 == 0
  }
}
