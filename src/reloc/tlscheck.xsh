##! Refuses local-exec thread-local relocations that a shared output cannot carry, and those against a symbol imported from
##! a shared library in an executable.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request

const ARM64_TLSLE_ADD_TPREL_HI12 = 549
const ARM64_TLSLE_MOVW_TPREL_G1 = 545
const ARM64_TLSLE_MOVW_TPREL_G1_NC = 546
const ARM64_TLSLE_MOVW_TPREL_G0 = 547
const ARM64_TLSLE_MOVW_TPREL_G0_NC = 548
const ARM64_TLSLE_MOVW_TPREL_G2 = 544
const ARM64_TLSLE_ADD_TPREL_LO12 = 550
const ARM64_TLSLE_ADD_TPREL_LO12_NC = 551
const ARM64_TLSLE_LDST8_TPREL_LO12_NC = 553
const ARM64_TLSLE_LDST16_TPREL_LO12_NC = 555
const ARM64_TLSLE_LDST32_TPREL_LO12_NC = 557
const ARM64_TLSLE_LDST64_TPREL_LO12_NC = 559
const ARM64_TLSLE_LDST128_TPREL_LO12_NC = 571

const AMD64_TPOFF32 = 23
const AMD64_TPOFF64 = 18

const SHF_ALLOC = 2

pure arm64_tlsle_name(kind: Int) -> Str? {
  if kind == ARM64_TLSLE_MOVW_TPREL_G2 { return "R_AARCH64_TLSLE_MOVW_TPREL_G2" }
  if kind == ARM64_TLSLE_MOVW_TPREL_G1 { return "R_AARCH64_TLSLE_MOVW_TPREL_G1" }
  if kind == ARM64_TLSLE_MOVW_TPREL_G1_NC { return "R_AARCH64_TLSLE_MOVW_TPREL_G1_NC" }
  if kind == ARM64_TLSLE_MOVW_TPREL_G0 { return "R_AARCH64_TLSLE_MOVW_TPREL_G0" }
  if kind == ARM64_TLSLE_MOVW_TPREL_G0_NC { return "R_AARCH64_TLSLE_MOVW_TPREL_G0_NC" }
  if kind == ARM64_TLSLE_ADD_TPREL_HI12 { return "R_AARCH64_TLSLE_ADD_TPREL_HI12" }
  if kind == ARM64_TLSLE_ADD_TPREL_LO12 { return "R_AARCH64_TLSLE_ADD_TPREL_LO12" }
  if kind == ARM64_TLSLE_ADD_TPREL_LO12_NC { return "R_AARCH64_TLSLE_ADD_TPREL_LO12_NC" }
  if kind == ARM64_TLSLE_LDST8_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST8_TPREL_LO12_NC" }
  if kind == ARM64_TLSLE_LDST16_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST16_TPREL_LO12_NC" }
  if kind == ARM64_TLSLE_LDST32_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST32_TPREL_LO12_NC" }
  if kind == ARM64_TLSLE_LDST64_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST64_TPREL_LO12_NC" }
  if kind == ARM64_TLSLE_LDST128_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST128_TPREL_LO12_NC" }
  null
}

pure tlsle_name(machine: request.Machine, kind: Int) -> Str? {
  match machine {
    request.Amd64 => if kind == AMD64_TPOFF32 { "R_X86_64_TPOFF32" } else if kind == AMD64_TPOFF64 { "R_X86_64_TPOFF64" } else { null }
    request.Arm64 => arm64_tlsle_name(kind)
  }
}

## Refuses every local-exec thread-local relocation a shared output or an imported symbol cannot use.
export pure validate(objects: List[object.Object], sites: Map[plan.Site], imports: Map[Bool], machine: request.Machine, kind: request.OutputKind) -> Result[Unit, failure.LinkError] {
  var lines: List[Str] = []
  for unit in objects {
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(SHF_ALLOC) == 0 { continue }
      let relocations = unit.relocations[section_index]
      let entry_kinds = relocations.kinds
      let entry_symbols = relocations.symbols
      let symbol_table = unit.symbols
      for entry_index in range(object.relocation_count(relocations)) {
        let name = tlsle_name(machine, entry_kinds[entry_index])
        if name == null { continue }
        let symbol_index = entry_symbols[entry_index]
        let symbol_name = symbol_table.names[symbol_index]
        let label = name ?? ""
        if kind == request.Shared {
          lines += [f"{unit.name}:({section.name}): relocation {label} against `{symbol_name}` can not be used when making a shared object; recompile with -fPIC"]
        } else if symbol_index >= unit.first_global and !(symbol_name in sites) and symbol_name in imports {
          lines += [f"{unit.name}:({section.name}): relocation {label} can not be used against imported TLS symbol `{symbol_name}`"]
        }
      }
    }
  }
  if lines.is_empty() { return Ok(()) }
  Err(failure.LinkError.Report(lines: lines))
}
