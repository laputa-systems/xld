##! What a debug section's relocation writes when its target was discarded.

use src.contracts.object
use src.contracts.plan
use src.contracts.request

const R_X86_64_64 = 1
const R_AARCH64_ABS64 = 257

## True when the section holds debug information.
export pure in_debug(name: Str) -> Bool {
  name.starts_with(".debug_")
}

## True when the symbol's section is in no output section, so it has neither an address nor an offset.
export pure is_dead(resolution: plan.Resolution, layout: plan.Layout, site: plan.Site) -> Bool {
  let place = object.symbol_place(resolution.objects[site.object].symbols, site.symbol)
  match place {
    object.InSection(index) => layout.addresses[site.object][index] == null and layout.positions[site.object][index] == null
    object.InObject(owner, index) => layout.addresses[owner][index] == null and layout.positions[owner][index] == null
    else => false
  }
}

## The value a 64-bit absolute relocation in the named debug section takes for a dead target, or null for any other
## relocation. Zero marks a dead record; the range and location lists reserve zero as their terminator, so they use one.
export pure value(machine: request.Machine, kind: Int, section: Str) -> Int? {
  let absolute = match machine {
    request.Amd64 => kind == R_X86_64_64
    request.Arm64 => kind == R_AARCH64_ABS64
  }
  if !absolute { return null }
  if section == ".debug_loc" or section == ".debug_ranges" { 1 } else { 0 }
}
