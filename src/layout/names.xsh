##! The output section an input section joins, with --unique and -z keep-text-section-prefix honored before the
##! donor's prefix merging.

use src.contracts.request
use src.layout.initfini
use src.layout.placement

const MERGED_NAMES = [".text", ".rodata", ".data", ".bss", ".tdata", ".tbss", ".sdata", ".sbss", ".srodata", ".gcc_except_table"]

## The output section name of an input section. merged keeps the name of a section the merge pass built for a
## SHF_MERGE group, as the donor keeps every merge section's name.
export pure output_name(name: Str, kind: Int, merged: Bool, prepared: placement.Prepared) -> Str {
  if placement.unique_name(prepared, name) { return name }
  let array = initfini.output_name(name, kind)
  if array != null { return array ?? name }
  if merged { return name }
  let kept = placement.text_prefix_name(prepared, name)
  if kept != null { return kept ?? name }
  if name == ".text.startup" or name.starts_with(".text.startup.") { return ".text.startup" }
  if name == ".text.exit" or name.starts_with(".text.exit.") { return ".text.exit" }
  if name == ".data.rel.ro" or name.starts_with(".data.rel.ro.") { return ".data.rel.ro" }
  for stem in [".gnu.linkonce.t", ".gnu.linkonce.r", ".gnu.linkonce.d.rel.ro", ".gnu.linkonce.d", ".gnu.linkonce.b", ".gnu.linkonce.s", ".gnu.linkonce.sb", ".gnu.linkonce.td", ".gnu.linkonce.tb", ".gnu.linkonce.wi"] {
    if name == stem or name.starts_with(stem + ".") { return stem }
  }
  for base in MERGED_NAMES {
    if name == base or name.starts_with(base + ".") { return base }
  }
  name
}
