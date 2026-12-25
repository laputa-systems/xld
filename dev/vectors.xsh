# Fails unless every relocation type with recorded vectors is implemented and right.
# Usage: xsh dev/vectors.xsh -- x86_64|aarch64
use tests.reloc.vectors

cli main(machine: Str) {
  let report = vectors.compare(machine)?
  for line in report.wrong { eprint f"vectors: {line}" }
  if !report.missing.is_empty() { eprint f"vectors: not implemented: {report.missing.join(" ")}" }
  print f"vectors: {machine}: {report.compared - report.wrong.len()} right, {report.wrong.len()} wrong, {report.missing.len()} types missing"
  exit 1 if !report.wrong.is_empty() or !report.missing.is_empty() or report.compared == 0
}
