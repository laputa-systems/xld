# In the lab: decides which cases count, from four suite runs on this host, and rewrites this host's rows of conformance/cases.tsv.
# A case counts only if the donor passes it twice and both control linkers fail it. Everything else is excluded with its reason.
# Usage: xsh freeze.xsh -- DIRECTORY   (holds donor.tsv, donor-again.tsv, reject.tsv and hollow.tsv)

type Row = {id: Str, machine: Str, sha256: Str, gate: Str, detail: Str}
type Result4 = {status: Str, sha256: Str, detail: Str}

const VALUE_OPTIONS = ["-z", "-m", "-o", "-e", "-L", "-l", "-T", "-rpath", "-soname", "-h", "-dynamic-linker", "-plugin", "-u", "-y", "-b", "--defsym", "--version-script", "--dynamic-list"]
const DROPPED_OPTIONS = ["-m", "-o", "-plugin"]

proc results(path: Path) -> Map[Result4] {
  var rows: Map[Result4] = {}
  for line in path.lines()? {
    if line.starts_with("#") { continue }
    let fields = line.split("\t")
    rows[fields[0] + "\t" + fields[1]] = Result4(status: fields[3], sha256: fields[4], detail: fields[5])
  }
  rows
}

pure add(items: List[Str], item: Str) -> List[Str] {
  if item in items { items } else { items + [item] }
}

# The options and unusual inputs a case's links use, without their values, sorted.
pure needs(log: List[Str]) -> List[Str] {
  var found: List[Str] = []
  var index = 0
  while index < log.len() {
    let argument = log[index]
    index += 1
    if argument == "--end-of-link--" { continue }
    if argument in VALUE_OPTIONS {
      let value = if index < log.len() { log[index] } else { "" }
      index += 1
      if argument not in DROPPED_OPTIONS { found = add(found, if argument == "-z" { f"-z {value.split("=")[0]}" } else { argument }) }
    } else if argument.starts_with("-plugin-opt=") or argument.starts_with("-m") {
      continue
    } else if argument.starts_with("-L") or argument.starts_with("-l") or argument.starts_with("-z") {
      found = add(found, if argument.starts_with("-z") { f"-z {argument.byte_slice(2).split("=")[0]}" } else { argument.byte_slice(0, 2) })
    } else if argument.starts_with("-") {
      let equals = argument.find("=")
      found = add(found, if equals == null { argument } else { argument.byte_slice(0, equals + 1) })
    } else if argument.starts_with("@") {
      found = add(found, "@FILE")
    } else if ".so" in argument {
      found = add(found, "input.so")
    } else if argument.ends_with(".a") {
      found = add(found, "input.a")
    }
  }
  found |> sort()
}

pure gate(id: Str, options: List[Str]) -> Str {
  if id.starts_with("ladder/") { return "ladder" }
  for option in ["-shared", "--shared", "-Bshareable", "-dynamic-linker", "--dynamic-linker=", "input.so"] {
    if option in options { return "dynamic" }
  }
  "static"
}

let folder = fp"{args[0]}"
let donor = results(folder / "donor.tsv")?
let again = results(folder / "donor-again.tsv")?
let reject = results(folder / "reject.tsv")?
let hollow = results(folder / "hollow.tsv")?

var rows: Map[Row] = {}
let manifest = p"/xld/conformance/cases.tsv"
if manifest.exists()? {
  for line in manifest.lines()? {
    if line.starts_with("#") { continue }
    let fields = line.split("\t")
    # Rows this host does not cover stay as another host froze them.
    let host_row = any_machine(donor, fields[1], fields[0])
    if !host_row { rows[fields[0] + "\t" + fields[1]] = Row(id: fields[0], machine: fields[1], sha256: fields[2], gate: fields[3], detail: fields[4]) }
  }
}

pure any_machine(covered: Map[Result4], machine: Str, id: Str) -> Bool {
  for key in covered.keys() {
    if key.ends_with("\t" + machine) and key.split("/")[0] == id.split("/")[0] { return true }
  }
  false
}

for {key, value} in donor {
  let fields = key.split("\t")
  let id = fields[0]
  let log = folder / "donor.tsv.d" / f"{id.replace("/", with: ".")}.{fields[1]}.argv"
  let options = if log.exists()? { needs(log.read_bytes()?.decode_lossy().lines()) } else { [] }
  let script = if id.starts_with("donor/") { fp"/opt/donor/tests/elf/{id.byte_slice(6)}.sh".read_text()? } else { "" }
  let excluded = if value.status == "skip" {
    "the donor's script skips itself here"
  } else if value.status != "pass" {
    f"the donor does not pass here: {value.status} {value.detail}"
  } else if again[key].status != "pass" {
    "the donor's result is not repeatable"
  } else if reject[key].status == "pass" {
    "vacuous: passes with a linker that always fails"
  } else if hollow[key].status == "pass" {
    "vacuous: passes with a linker that writes a stub"
  } else if "-flto" in script or "lto" in id {
    "link-time optimization is out of scope"
  } else if "-run" in options {
    "-run starts another program, which is out of scope"
  } else {
    ""
  }
  rows[key] = Row(id: id, machine: fields[1], sha256: value.sha256, gate: if excluded == "" { gate(id, options) } else { "excluded" }, detail: if excluded == "" { options.join(" ") } else { excluded })
}
let lines = [f"{row.id}\t{row.machine}\t{row.sha256}\t{row.gate}\t{row.detail}" for {value: row} in rows]
manifest.write_atomic("# id\tmachine\tsha256\tgate\toptions, or the reason for exclusion\n" + lines.join("\n") + "\n")?
