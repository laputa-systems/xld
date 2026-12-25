use tests.reloc.vectors

test implemented_amd64_relocations_match_the_donor {
  let report = vectors.compare("x86_64")?
  assert report.compared > 0
  assert report.wrong.is_empty(), report.wrong.join("\n")
}

test implemented_arm64_relocations_match_the_donor {
  let report = vectors.compare("aarch64")?
  assert report.compared > 0
  assert report.wrong.is_empty(), report.wrong.join("\n")
}
