use src.cli.response
use src.contracts.failure
use src.io.response_files

pure words(text: Str) -> List[Str] {
  match response.split(text) {
    Ok(found) => found
    Err(problem) => {
      assert false, f"split failed: {problem.message}"
      []
    }
  }
}

pure split_failure(text: Str) -> Str {
  match response.split(text) {
    Ok(_) => ""
    Err(problem) => problem.message
  }
}

test whitespace_separates {
  assert words("") == []
  assert words(" \t\n\r\n ") == []
  assert words("-static  -o\tout\nx.o\r\n") == ["-static", "-o", "out", "x.o"]
}

test quotes_group_and_vanish {
  assert words("'with space.o' \"a b\" c") == ["with space.o", "a b", "c"]
  assert words("pre'mid dle'post") == ["premid dlepost"]
  assert words("'it\"s' \"it's\"") == ["it\"s", "it's"]
  assert words("'' x") == ["", "x"]
  assert words("a\"\"") == ["a"]
}

test backslash_keeps_the_next_character {
  assert words("a\\ b c") == ["a b", "c"]
  assert words("\\'q\\\" \\\\") == ["'q\"", "\\"]
  assert words("'a\\'b'") == ["a'b"]
  assert words("\"x\\\"y\"") == ["x\"y"]
  assert words("é\\é") == ["éé"]
}

test unclosed_quote_and_trailing_backslash_are_refused {
  assert split_failure("a 'b") == "premature end of input"
  assert split_failure("\"") == "premature end of input"
  assert split_failure("a\\") == "premature end of input"
  assert split_failure("'a\\") == "premature end of input"
}

test files_expand_and_missing_ones_stay {
  tempdir dir {
    let inner = fp"{dir}/inner"
    let outer = fp"{dir}/outer"
    inner.write("-o 'two words'\n")
    outer.write(f"-static @{inner.display()} \"@{dir}/none\" end\n")
    let found = response_files.expand(["first", f"@{outer.display()}", "@no-such-file", "@"])
    match found {
      Ok(list) => assert list == ["first", "-static", "-o", "two words", f"@{dir}/none", "end", "@no-such-file", "@"], f"{list.join("|")}"
      Err(problem) => assert false, problem.message
    }
  }
}

test collected_expansion_keeps_the_files_read {
  tempdir dir {
    let inner = fp"{dir}/inner"
    let outer = fp"{dir}/outer"
    inner.write("b.o\n")
    outer.write(f"a.o @{inner.display()}\n")
    match response_files.expand_collect([f"@{outer.display()}"]) {
      Ok(expanded) => {
        assert expanded.args == ["a.o", "b.o"]
        let names = expanded.captures |> map .name
        assert names == [f"{outer.display()}", f"{inner.display()}"]
        assert expanded.captures[0].data == bytes.from_text(f"a.o @{inner.display()}\n")
      }
      Err(problem) => assert false, problem.message
    }
  }
}

test files_that_include_themselves_are_refused {
  tempdir dir {
    let first = fp"{dir}/first"
    let second = fp"{dir}/second"
    first.write(f"a @{second.display()}\n")
    second.write(f"b @{first.display()}\n")
    match response_files.expand([f"@{first.display()}"]) {
      Ok(_) => assert false, "a cycle was expanded"
      Err(problem) => assert problem.message.ends_with("response file includes itself"), problem.message
    }
    let own = fp"{dir}/own"
    own.write(f"@{own.display()}")
    match response_files.expand([f"@{own.display()}"]) {
      Ok(_) => assert false, "a self-include was expanded"
      Err(problem) => assert problem.message.ends_with("response file includes itself"), problem.message
    }
  }
}

test a_broken_file_is_refused_with_its_name {
  tempdir dir {
    let broken = fp"{dir}/broken"
    broken.write("a 'b")
    match response_files.expand([f"@{broken.display()}"]) {
      Ok(_) => assert false, "an unclosed quote was accepted"
      Err(problem) => assert problem.message == f"{broken.display()}: premature end of input", problem.message
    }
  }
}
