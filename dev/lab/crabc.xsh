##! Crabc static sysroot qualification suite. Extracts the pinned Crabc static archive inside the
##! Linux lab, verifies its manifest and XSH release receipts, then links C fixtures with xld and the
##! donor mold and checks determinism, verify.xsh, compare.xsh, and runtime behaviour. dev/crabc.sh runs it.
##! Usage: xsh crabc.xsh -- TRIPLE REVISION LOCK RECEIPT MANIFEST REPO TARBALL OUT_RECEIPTS

type ReceiptMember = {member: Str, size: Int, sha256: Str}
type ReceiptTarget = {
  target: Str,
  crabc_release: Str,
  crabc_commit: Str,
  archive_url: Str,
  archive_size: Int,
  archive_sha256: Str,
  libc_member_count: Int,
  libc_members: List[ReceiptMember],
  xsh_source_revision: Str,
  xsh_binary_sha256: Str,
  xsht_binary_sha256: Str,
}
type Receipt = {schema_version: Int, targets: List[ReceiptTarget]}
type DriverMode = {id: Str, elf_type: Str, crt_object: Str}
type Driver = {format: Str, modes: List[DriverMode]}
type Installed = {files: Map[Str]}
type ManifestDoc = {schema: Int, format: Str, target: Str, installed: Installed, sealed_static_driver: Driver}
type Case = {id: Str, mode: Str, features: Str, sources: Str, source_sha256: Str, stdout: Str, exit_code: Int}
type Member = {name: Str, size: Int, sha256: Str}
type Captured = {code: Int, out: Bytes, err: Bytes}
type Outcome = {
  id: Str,
  target: Str,
  mode: Str,
  features: Str,
  fixture_sha256: Str,
  xld_bytes: Int,
  xld_sha256: Str,
  mold_bytes: Int,
  mold_sha256: Str,
  deterministic: Bool,
  verify: Str,
  compare: Str,
  behavior: Str,
  status: Str,
  detail: Str,
}
type Context = {
  triple: Str,
  machine: Str,
  arch: Str,
  revision: Str,
  sysroot: Path,
  unwind: Path,
  repo: Path,
  workspace: Path,
  mode_pie: DriverMode,
  mode_exec: DriverMode,
}
type Report = {header: Str, outcomes: List[Outcome], summary: Str}

proc host_machine() -> Str {
  run.text uname -m |> trim()
}

proc capture(argv: List[Str], cwd: Path) -> Captured {
  let program = argv[0]
  let rest = argv[1..]
  let finished = cd (cwd) { run.capture --bytes $program @rest ? }?
  let code = finished.status.exit_code() ?? 255
  Captured(code:, out: finished.stdout, err: finished.stderr)
}

pure lock_value(text: Str, section: Str, key: Str) -> Str? {
  var current = ""
  for line in text.lines() {
    let trimmed = line.trim()
    if trimmed == "" or trimmed.starts_with("#") { continue }
    if trimmed.starts_with("[") and trimmed.ends_with("]") {
      current = trimmed.byte_slice(1, trimmed.byte_len() - 2)
      continue
    }
    let equals = trimmed.find("=") ?? -1
    if equals < 0 { continue }
    let name = trimmed.byte_slice(0, equals).trim()
    let value = trimmed.byte_slice(equals + 1).trim()
    let unquoted = if value.starts_with("\"") and value.ends_with("\"") {
      value.byte_slice(1, value.byte_len() - 2)
    } else {
      value
    }
    if current == section and name == key { return unquoted }
  }
  null
}

proc required_lock(text: Str, section: Str, key: Str) -> Result[Str] {
  let value = lock_value(text, section, key) ?? ""
  if value == "" { fail f"crabc: lock has no {section}.{key}" }
  Ok(value)
}

proc parse_cases(path: Path) -> Result[List[Case]] {
  var cases: List[Case] = []
  for line in path.lines()? {
    if line.is_empty() or line.starts_with("#") { continue }
    let fields = line.split("\t")
    if fields.len() != 7 { fail f"crabc: malformed manifest row: {line}" }
    cases += [Case(
      id: fields[0],
      mode: fields[1],
      features: fields[2],
      sources: fields[3],
      source_sha256: fields[4],
      stdout: fields[5],
      exit_code: fields[6].parse_int() ?? -1,
    )]
  }
  if cases.is_empty() { fail "crabc: manifest has no cases" }
  Ok(cases)
}

# Parses a System V / GNU ar archive into its members with data SHA-256s.
proc archive_members(data: Bytes) -> Result[List[Member]] {
  if data.len() < 8 or !data.starts_with(b"!<arch>\n") { fail "crabc: libc.a is not an ar archive" }
  var offset = 8
  var long_names = b""
  var members: List[Member] = []
  while offset < data.len() {
    if offset + 60 > data.len() { fail "crabc: libc.a has a truncated member header" }
    let header = data.slice(offset, length: 60)
    let field = header.slice(0, length: 16).decode_lossy().trim()
    let size_text = header.slice(48, length: 10).decode_lossy().trim()
    let size = size_text.parse_int() ?? -1
    if size < 0 or f"{size}" != size_text { fail "crabc: libc.a has a bad member size" }
    let start = offset + 60
    if start + size > data.len() { fail "crabc: libc.a has a truncated member" }
    let body = data.slice(start, length: size)
    if field == "//" {
      long_names = body
    } else if field != "/" and field != "/SYM64/" {
      var name = field
      if field.starts_with("/") {
        let index = field.byte_slice(1).trim().parse_int() ?? -1
        let end = long_names.find(b"/\n", start: index) ?? -1
        if index < 0 or end < index { fail "crabc: libc.a has a bad long member name" }
        name = long_names.slice(index, length: end - index).decode_lossy()
      } else if field.ends_with("/") {
        name = field.byte_slice(0, field.byte_len() - 1)
      }
      members += [Member(name:, size:, sha256: hash.sha256(body).hex())]
    }
    offset = start + size + size % 2
  }
  Ok(members)
}

proc extract_sysroot(tarball_path: Path, workspace: Path, lock_text: Str, triple: Str) -> Result[Path] {
  let pin_size = required_lock(lock_text, f"crabc.{triple}", "size")?.parse_int() ?? -1
  let pin_sha = required_lock(lock_text, f"crabc.{triple}", "sha256")?
  let archive_bytes = tarball_path.read_bytes()?
  if archive_bytes.len() != pin_size or hash.sha256(archive_bytes).hex() != pin_sha {
    fail f"crabc: sysroot archive is {archive_bytes.len()} B with SHA-256 {hash.sha256(archive_bytes).hex()}; crabc.lock pins {pin_size} B with {pin_sha}"
  }
  let extracted = workspace / "extracted"
  extracted.mkdir(parents: true)?
  let unpacked = capture(["tar", "-xJf", tarball_path.display(), "-C", extracted.display()], workspace)
  if unpacked.code != 0 or unpacked.err.len() != 0 {
    fail f"crabc: could not extract the sysroot archive: {unpacked.err.decode_lossy().trim()}"
  }
  let sysroot = extracted / f"crabc-static-{triple}/sysroot"
  if !fp"{sysroot}/share/crabc/manifest.json".exists()? {
    fail "crabc: archive has no static sysroot manifest"
  }
  Ok(sysroot)
}

proc verify_manifest(sysroot: Path, triple: Str, arch: Str) -> Result[ManifestDoc] {
  let document = json.read(fp"{sysroot}/share/crabc/manifest.json")?.require(ManifestDoc)?
  let arch_label = if arch == "x86_64" { "x86-64" } else { "aarch64" }
  if document.schema != 1 or document.target != triple or document.format != f"crabc-{arch_label}-owned-static-sysroot-v1" {
    fail "crabc: sysroot manifest names another product"
  }
  let driver = document.sealed_static_driver
  if driver.format != f"crabc-{arch_label}-sealed-static-driver-v1" {
    fail "crabc: sysroot manifest binds another static driver"
  }
  let files = document.installed.files
  for relative in files.keys() {
    let expected = files.get(relative) ?? ""
    if relative.starts_with("/") or ".." in relative.split("/") {
      fail f"crabc: sysroot manifest has an unsafe path {relative}"
    }
    let path = fp"{sysroot}/{relative}"
    if !path.exists()? { fail f"crabc: sysroot is missing {relative}" }
    if hash.sha256(path.read_bytes()?).hex() != expected {
      fail f"crabc: sysroot file {relative} does not match its manifest"
    }
  }
  let prefix = f"{sysroot.display()}/"
  var seen = 0
  for entry in fs.walk(sysroot, gitignore: false, hidden: true)? {
    let display = entry.path.display()
    if display == sysroot.display() or !display.starts_with(prefix) { continue }
    let relative = display.byte_slice(prefix.byte_len())
    if entry.kind == "directory" { continue }
    if entry.kind != "file" { fail f"crabc: sysroot has a non-regular entry {relative}" }
    if relative == "share/crabc/manifest.json" { continue }
    if relative not in files { fail f"crabc: sysroot has an unlisted file {relative}" }
    seen += 1
  }
  if seen != files.len() { fail f"crabc: sysroot has {seen} listed files; the manifest lists {files.len()}" }
  Ok(document)
}

proc find_mode(document: ManifestDoc, id: Str) -> Result[DriverMode] {
  for mode in document.sealed_static_driver.modes {
    if mode.id == id { return Ok(mode) }
  }
  fail f"crabc: manifest driver has no {id} mode"
}

proc verify_receipt(receipt_path: Path, lock_text: Str, triple: Str, sysroot: Path) -> Result[ReceiptTarget] {
  let pin_url = required_lock(lock_text, f"crabc.{triple}", "url")?
  let pin_size = required_lock(lock_text, f"crabc.{triple}", "size")?.parse_int() ?? -1
  let pin_sha = required_lock(lock_text, f"crabc.{triple}", "sha256")?
  let pin_commit = required_lock(lock_text, f"crabc.{triple}", "commit")?
  let xsh_revision = required_lock(lock_text, "", "xsh_revision")?
  let receipt_size = required_lock(lock_text, "receipts", "size")?.parse_int() ?? -1
  let receipt_sha = required_lock(lock_text, "receipts", "sha256")?

  let receipt_bytes = receipt_path.read_bytes()?
  if receipt_bytes.len() != receipt_size or hash.sha256(receipt_bytes).hex() != receipt_sha {
    fail "crabc: release receipts digest does not match crabc.lock"
  }
  let document = json.decode(receipt_bytes.decode_lossy())?.require(Receipt)?
  if document.schema_version != 1 { fail "crabc: unexpected release receipts schema" }
  var target_row = ReceiptTarget(
    target: "", crabc_release: "", crabc_commit: "", archive_url: "", archive_size: 0,
    archive_sha256: "", libc_member_count: 0, libc_members: [], xsh_source_revision: "",
    xsh_binary_sha256: "", xsht_binary_sha256: "",
  )
  var found = false
  for row in document.targets {
    if row.target == triple {
      target_row = row
      found = true
    }
  }
  if !found { fail f"crabc: release receipts have no target {triple}" }
  if target_row.archive_url != pin_url or target_row.archive_size != pin_size or target_row.archive_sha256 != pin_sha {
    fail "crabc: release receipts disagree with crabc.lock"
  }
  if target_row.crabc_commit != pin_commit { fail "crabc: release receipts name another Crabc commit" }
  if target_row.xsh_source_revision != xsh_revision { fail "crabc: release receipts name another XSH revision" }

  let libc_bytes = fp"{sysroot}/usr/lib/libc.a".read_bytes()?
  let members = archive_members(libc_bytes)?
  if members.len() != target_row.libc_member_count or members.len() != target_row.libc_members.len() {
    fail f"crabc: libc.a has {members.len()} members; release receipts name {target_row.libc_member_count}"
  }
  var expected: Map[ReceiptMember] = {}
  for member in target_row.libc_members { expected[member.member] = member }
  var seen: Map[Bool] = {}
  for member in members {
    if member.name in seen { fail f"crabc: libc.a repeats member {member.name}" }
    seen[member.name] = true
    let found_member = expected.get(member.name) ?? null
    if found_member == null { fail f"crabc: libc.a member {member.name} is absent from the release receipts" }
    let row = found_member ?? ReceiptMember(member: "", size: -1, sha256: "")
    if row.size != member.size or row.sha256 != member.sha256 {
      fail f"crabc: libc.a member {member.name} does not match the release receipts"
    }
  }
  let xsh_sha = hash.sha256(fp"/opt/xsh/xsh".read_bytes()?).hex()
  let xsht_sha = hash.sha256(fp"/opt/xsh/xsht".read_bytes()?).hex()
  if xsh_sha != target_row.xsh_binary_sha256 or xsht_sha != target_row.xsht_binary_sha256 {
    fail "crabc: the lab XSH/XSHT binaries do not match the release receipts"
  }
  Ok(target_row)
}

# The sealed static driver's owned_link_plan: static, no interpreter, relro/now, gc-sections,
# the mode's CRT, application objects, libc and builtins (grouped on aarch64), and crtn.
proc link_args(mode: DriverMode, objects: List[Str], output: Str, sysroot: Path, machine: Str) -> List[Str] {
  var args: List[Str] = ["-static"]
  if mode.id == "static-pie" { args += ["-pie"] }
  args += [
    "--no-dynamic-linker", "--no-undefined", "--eh-frame-hdr", "--gc-sections",
    "-z", "relro", "-z", "now", "-e", "_start",
    f"{sysroot}/usr/lib/{mode.crt_object}", f"{sysroot}/usr/lib/crti.o",
  ]
  args += objects
  if machine == "aarch64" { args += ["--start-group"] }
  args += [f"{sysroot}/usr/lib/libc.a", f"{sysroot}/usr/lib/libcrabc-builtins.a"]
  if machine == "aarch64" { args += ["--end-group"] }
  args += [f"{sysroot}/usr/lib/crtn.o", "-o", output]
  args
}

pure allowed_compare_line(line: Str) -> Bool {
  if line.starts_with("compare: section missing or different in candidate: .hash:") { return true }
  if line.starts_with("compare: section missing or different in candidate: .gnu.hash:") { return true }
  if line.starts_with("compare: section missing or different in candidate: .dynsym:") { return true }
  if line.starts_with("compare: section missing or different in candidate: .dynstr:") { return true }
  false
}

pure fail_outcome(case: Case, target: Str, fixture_sha: Str, detail: Str) -> Outcome {
  Outcome(
    id: case.id, target:, mode: case.mode, features: case.features, fixture_sha256: fixture_sha,
    xld_bytes: 0, xld_sha256: "", mold_bytes: 0, mold_sha256: "", deterministic: false,
    verify: "", compare: "", behavior: "", status: "fail", detail:,
  )
}

proc run_case(ctx: Context, case: Case) -> Outcome {
  let dir = ctx.workspace / case.id
  dir.mkdir(parents: true)?
  let source_paths = case.sources.split(",")
  var parts: List[Bytes] = []
  for source in source_paths { parts += [(ctx.repo / source).read_bytes()?] }
  let fixture_sha = hash.sha256(bytes.concat(parts)).hex()
  if fixture_sha != case.source_sha256 {
    return fail_outcome(case, ctx.triple, fixture_sha, f"fixture digest {fixture_sha} differs from manifest {case.source_sha256}")
  }
  let mode = if case.mode == "static-pie" { ctx.mode_pie } else if case.mode == "static-et-exec" { ctx.mode_exec } else {
    return fail_outcome(case, ctx.triple, fixture_sha, f"unknown mode {case.mode}")
  }

  var objects: List[Str] = []
  var index = 0
  for source in source_paths {
    let object = f"{dir}/object-{index}.o"
    var compile: List[Str] = [
      "gcc", "-nostdinc",
      "-isystem", f"{ctx.sysroot}/usr/include",
      "-isystem", f"{ctx.sysroot}/usr/include/crabc-linux-uapi",
      "-fstack-protector-strong",
    ]
    if ctx.machine == "aarch64" { compile += ["-mno-outline-atomics"] }
    compile += ["-O2", if case.mode == "static-pie" { "-fPIE" } else { "-fno-pie" }, "-c", f"{ctx.repo}/{source}", "-o", object]
    let built = capture(compile, dir)
    if built.code != 0 or built.err.len() != 0 {
      return fail_outcome(case, ctx.triple, fixture_sha, f"gcc failed ({built.code}): {built.err.decode_lossy().trim()}")
    }
    objects += [object]
    index += 1
  }

  let xld_first = f"{dir}/xld-1"
  let xld_second = f"{dir}/xld-2"
  let mold_output = f"{dir}/mold"
  let args_first = link_args(mode, objects, xld_first, ctx.sysroot, ctx.machine)
  let args_second = link_args(mode, objects, xld_second, ctx.sysroot, ctx.machine)
  let args_mold = link_args(mode, objects, mold_output, ctx.sysroot, ctx.machine)

  let first = capture(["xsh", "/xld/src/main.xsh", "--"] + args_first, dir)
  if first.code != 0 or first.err.len() != 0 {
    return fail_outcome(case, ctx.triple, fixture_sha, f"xld failed ({first.code}): {first.err.decode_lossy().trim()}")
  }
  let second = capture(["xsh", "/xld/src/main.xsh", "--"] + args_second, dir)
  if second.code != 0 or second.err.len() != 0 {
    return fail_outcome(case, ctx.triple, fixture_sha, f"second xld link failed ({second.code}): {second.err.decode_lossy().trim()}")
  }
  let xld_bytes = fp"{xld_first}".read_bytes()?
  let second_bytes = fp"{xld_second}".read_bytes()?
  let xld_sha = hash.sha256(xld_bytes).hex()
  if xld_sha != hash.sha256(second_bytes).hex() {
    return fail_outcome(case, ctx.triple, fixture_sha, "two identical xld links gave different bytes")
  }

  let mold = capture(["/opt/donor/mold", "--no-fork"] + args_mold, dir)
  if mold.code != 0 or mold.err.len() != 0 {
    return fail_outcome(case, ctx.triple, fixture_sha, f"mold failed ({mold.code}): {mold.err.decode_lossy().trim()}")
  }
  let mold_bytes = fp"{mold_output}".read_bytes()?
  let mold_sha = hash.sha256(mold_bytes).hex()

  let verify_xld = capture(["xsh", "/xld/dev/lab/verify.xsh", "--", xld_first], dir)
  if verify_xld.code != 0 or verify_xld.err.len() != 0 {
    return fail_outcome(case, ctx.triple, fixture_sha, f"verify.xsh rejected xld output: {verify_xld.err.decode_lossy().trim()}")
  }
  let verify_mold = capture(["xsh", "/xld/dev/lab/verify.xsh", "--", mold_output], dir)
  if verify_mold.code != 0 or verify_mold.err.len() != 0 {
    return fail_outcome(case, ctx.triple, fixture_sha, f"verify.xsh rejected mold output: {verify_mold.err.decode_lossy().trim()}")
  }

  let compared = capture(["xsh", "/xld/dev/runtime-fixture/compare.xsh", "--", mold_output, xld_first, ctx.arch], dir)
  var compare_tag = "equivalent"
  if compared.code == 1 {
    let lines = compared.err.decode_lossy().trim().split("\n")
    if lines.is_empty() or lines[0] == "" {
      return fail_outcome(case, ctx.triple, fixture_sha, "compare.xsh failed without diagnostics")
    }
    for line in lines {
      if !allowed_compare_line(line) {
        return fail_outcome(case, ctx.triple, fixture_sha, f"compare.xsh reported {line}")
      }
    }
    compare_tag = f"known-tables({lines.len()})"
  } else if compared.code != 0 {
    return fail_outcome(case, ctx.triple, fixture_sha, f"compare.xsh failed ({compared.code}): {compared.err.decode_lossy().trim()}")
  }

  let expected_stdout = f"{case.stdout}\n"
  let run_xld_dir = dir / "run-xld"
  let run_mold_dir = dir / "run-mold"
  run_xld_dir.mkdir(parents: true)?
  run_mold_dir.mkdir(parents: true)?
  let run_xld = capture(["sh", "-c", "printf 'crabc-stdin\\n' | \"$0\" alpha beta", xld_first], run_xld_dir)
  if run_xld.code != case.exit_code or run_xld.err.len() != 0 or run_xld.out.decode_lossy() != expected_stdout {
    return fail_outcome(case, ctx.triple, fixture_sha, f"xld output behaviour: exit {run_xld.code}, stdout {run_xld.out.decode_lossy().trim()}, stderr {run_xld.err.decode_lossy().trim()}")
  }
  let run_mold = capture(["sh", "-c", "printf 'crabc-stdin\\n' | \"$0\" alpha beta", mold_output], run_mold_dir)
  if run_mold.code != case.exit_code or run_mold.err.len() != 0 or run_mold.out.decode_lossy() != expected_stdout {
    return fail_outcome(case, ctx.triple, fixture_sha, f"mold output behaviour: exit {run_mold.code}, stdout {run_mold.out.decode_lossy().trim()}, stderr {run_mold.err.decode_lossy().trim()}")
  }

  Outcome(
    id: case.id, target: ctx.triple, mode: case.mode, features: case.features, fixture_sha256: fixture_sha,
    xld_bytes: xld_bytes.len(), xld_sha256: xld_sha,
    mold_bytes: mold_bytes.len(), mold_sha256: mold_sha,
    deterministic: true, verify: "pass", compare: compare_tag, behavior: "pass", status: "pass", detail: "",
  )
}

proc qualify(triple: Str, revision: Str, lock_path: Path, receipt_path: Path, manifest_path: Path, repo: Path, tarball_path: Path) -> Result[Report] {
  let machine = host_machine()
  let arch = if triple.starts_with("x86_64-") { "x86_64" } else if triple.starts_with("aarch64-") { "aarch64" } else { fail f"crabc: unknown target {triple}" }
  if machine != arch { fail f"crabc: {triple} is not the host machine {machine} (no emulated evidence)" }

  let lock_text = lock_path.read_text()?
  let cases = parse_cases(manifest_path)?
  let manifest_sha = hash.sha256(manifest_path.read_bytes()?).hex()
  let receipt_file_sha = hash.sha256(receipt_path.read_bytes()?).hex()
  let gcc_version = capture(["gcc", "--version"], repo).out.decode_lossy().split("\n")[0].trim()
  let xsh_version = capture(["xsh", "--version"], repo).out.decode_lossy().trim()

  let report = tempdir workspace {
    let sysroot = extract_sysroot(tarball_path, workspace, lock_text, triple)?
    let document = verify_manifest(sysroot, triple, arch)?
    let mode_pie = find_mode(document, "static-pie")?
    let mode_exec = find_mode(document, "static-et-exec")?
    if mode_pie.crt_object != "rcrt1.o" or mode_pie.elf_type != "ET_DYN" {
      fail "crabc: manifest static-pie mode disagrees with the driver contract"
    }
    if mode_exec.crt_object != "crt1.o" or mode_exec.elf_type != "ET_EXEC" {
      fail "crabc: manifest static-et-exec mode disagrees with the driver contract"
    }
    let receipt_target = verify_receipt(receipt_path, lock_text, triple, sysroot)?
    let ctx = Context(
      triple:, machine:, arch:, revision:, sysroot:,
      unwind: fp"{sysroot.parent()}/unwind/libcrabc-unwind.a",
      repo:, workspace:, mode_pie:, mode_exec:,
    )

    let libc_sha = hash.sha256(fp"{sysroot}/usr/lib/libc.a".read_bytes()?).hex()
    let crt1_sha = hash.sha256(fp"{sysroot}/usr/lib/crt1.o".read_bytes()?).hex()
    let rcrt1_sha = hash.sha256(fp"{sysroot}/usr/lib/rcrt1.o".read_bytes()?).hex()
    let crti_sha = hash.sha256(fp"{sysroot}/usr/lib/crti.o".read_bytes()?).hex()
    let crtn_sha = hash.sha256(fp"{sysroot}/usr/lib/crtn.o".read_bytes()?).hex()
    let builtins_sha = hash.sha256(fp"{sysroot}/usr/lib/libcrabc-builtins.a".read_bytes()?).hex()
    let unwind_sha = hash.sha256(ctx.unwind.read_bytes()?).hex()
    let manifest_file_sha = hash.sha256(fp"{sysroot}/share/crabc/manifest.json".read_bytes()?).hex()
    let header = f"# crabc-static\ttarget={triple}\trevision={revision}\txsh={xsh_version}\tgcc={gcc_version}" +
      f"\tarchive_sha256={receipt_target.archive_sha256}\tarchive_size={receipt_target.archive_size}" +
      f"\treceipt_sha256={receipt_file_sha}\tmanifest_sha256={manifest_file_sha}\tlibc_sha256={libc_sha}" +
      f"\tlibc_members={receipt_target.libc_member_count}\tcrt1_sha256={crt1_sha}\trcrt1_sha256={rcrt1_sha}" +
      f"\tcrti_sha256={crti_sha}\tcrtn_sha256={crtn_sha}\tbuiltins_sha256={builtins_sha}\tunwind_sha256={unwind_sha}" +
      f"\tcases_sha256={manifest_sha}"

    var passed = 0
    var outcomes: List[Outcome] = []
    for case in cases {
      let outcome = run_case(ctx, case)
      outcomes += [outcome]
      if outcome.status == "pass" { passed += 1 }
    }
    let summary = f"crabc: {triple} cases={outcomes.len()} passed={passed} failed={outcomes.len() - passed} revision={revision} archive={receipt_target.archive_sha256} receipt={receipt_file_sha} manifest={manifest_file_sha} libc_members={receipt_target.libc_member_count}"
    Report(header:, outcomes:, summary:)
  }?
  Ok(report)
}

proc main() {
  if args.len() != 8 { fail "usage: xsh crabc.xsh -- TRIPLE REVISION LOCK RECEIPT MANIFEST REPO TARBALL OUT_RECEIPTS" }
  let report = qualify(
    args[0], args[1], fp"{args[2]}", fp"{args[3]}", fp"{args[4]}", fp"{args[5]}", fp"{args[6]}",
  )?
  let out_path = fp"{args[7]}"
  var rows: List[Str] = [
    report.header,
    "# id\ttarget\tmode\tfeatures\tfixture_sha256\txld_bytes\txld_sha256\tmold_bytes\tmold_sha256\tdeterministic\tverify\tcompare\tbehavior\tstatus\tdetail",
  ]
  var passed = 0
  for outcome in report.outcomes {
    if outcome.status == "pass" { passed += 1 }
    rows += [f"{outcome.id}\t{outcome.target}\t{outcome.mode}\t{outcome.features}\t{outcome.fixture_sha256}\t{outcome.xld_bytes}\t{outcome.xld_sha256}\t{outcome.mold_bytes}\t{outcome.mold_sha256}\t{outcome.deterministic}\t{outcome.verify}\t{outcome.compare}\t{outcome.behavior}\t{outcome.status}\t{outcome.detail}"]
  }
  out_path.parent().mkdir(parents: true)?
  out_path.write_atomic(rows.join("\n") + "\n")?
  for outcome in report.outcomes {
    if outcome.status != "pass" { eprint f"crabc: {outcome.id} failed: {outcome.detail}" }
  }
  print $report.summary
  exit 1 if passed != report.outcomes.len()
}

main()
