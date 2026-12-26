##! The PT_NOTE segments: one for each run of adjacent note sections with the same alignment.

use src.contracts.abi
use src.contracts.plan

## The note segments of a layout whose chunks are placed. A segment spans from the start of its first note to the end of its last.
export pure segments(chunks: List[plan.Chunk], flags: Int = abi.PF_R) -> List[plan.Segment] {
  var found: List[plan.Segment] = []
  var open = false
  for chunk in chunks {
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
    if chunk.kind != abi.SHT_NOTE {
      open = false
      continue
    }
    let last = found.len() - 1
    if open and found[last].align == chunk.align {
      found[last].file_size = chunk.offset + chunk.size - found[last].offset
      found[last].memory_size = chunk.address + chunk.size - found[last].address
    } else {
      found += [plan.Segment(kind: abi.PT_NOTE, flags: flags, offset: chunk.offset, address: chunk.address, file_size: chunk.size, memory_size: chunk.size, align: chunk.align)]
    }
    open = true
  }
  found
}
