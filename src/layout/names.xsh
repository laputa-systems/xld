##! The output section an input section joins, with --unique and -z keep-text-section-prefix honored before the
##! donor's prefix merging.

use src.contracts.request
use src.layout.initfini
use src.layout.placement

const MERGED_NAMES = [".text", ".rodata", ".data", ".bss", ".tdata", ".tbss"]

## The output section name of an input section.
export pure output_name(name: Str, kind: Int, prepared: placement.Prepared) -> Str {
  if placement.unique_name(prepared, name) { return name }
  let array = initfini.output_name(name, kind)
  if array != null { return array ?? name }
  let kept = placement.text_prefix_name(prepared, name)
  if kept != null { return kept ?? name }
  if name == ".text.startup" or name.starts_with(".text.startup.") { return ".text.startup" }
  if name == ".text.exit" or name.starts_with(".text.exit.") { return ".text.exit" }
  if name == ".data.rel.ro" or name.starts_with(".data.rel.ro.") { return ".data.rel.ro" }
  for base in MERGED_NAMES {
    if name == base or name.starts_with(base + ".") { return base }
  }
  name
}
