##! Compares the relocation modules with the field bytes the donor wrote. dev/lab/vectors.sh records them.

use src.contracts.relocation
use src.reloc.amd64
use src.reloc.arm64

## The comparison's outcome. missing names the relocation types with vectors but no implementation.
export type Report = {compared: Int, missing: List[Str], wrong: List[Str]}

pure width_of(machine: Str, kind: Int) -> Int? {
  if machine == "x86_64" { amd64.width(kind) } else { arm64.width(kind) }
}

pure encoded(machine: Str, kind: Int, before: Bytes, operands: relocation.Operands) -> Str {
  let result = if machine == "x86_64" { amd64.encode(kind, before, operands) } else { arm64.encode(kind, before, operands) }
  match result {
    Ok(field) => field.hex()
    Err(relocation.EncodeError.OutOfRange {..}) => "out-of-range"
    Err(_) => "misaligned"
  }
}

## Runs every recorded vector for x86_64 or aarch64.
export proc compare(machine: Str) -> Report {
  var report = Report(compared: 0, missing: [], wrong: [])
  for line in fp"conformance/vectors/{machine}.tsv".lines()? {
    if line.starts_with("#") { continue }
    let fields = line.split("\t")
    let name = fields[0]
    let kind = fields[1] as Int
    let before = bytes.from_ints([hex_value(fields[5], index) for index in range(fields[5].byte_len() / 2)])?
    let width = width_of(machine, kind)
    if width == null {
      if name not in report.missing { report.missing += [name] }
      continue
    }
    report.compared += 1
    if width != before.len() {
      report.wrong += [f"{name}: width {width}, expected {before.len()}"]
      continue
    }
    let actual = encoded(machine, kind, before, relocation.Operands(symbol: fields[3] as Int, addend: fields[4] as Int, place: fields[2] as Int))
    if actual != fields[6] { report.wrong += [f"{name} S={fields[3]} A={fields[4]} P={fields[2]}: {actual}, expected {fields[6]}"] }
  }
  report
}

pure nibble(byte: Int) -> Int {
  if byte >= 97 { byte - 87 } else { byte - 48 }
}

pure hex_value(text: Str, index: Int) -> Int {
  nibble(text.byte_at(index * 2) ?? 48) * 16 + nibble(text.byte_at(index * 2 + 1) ?? 48)
}
