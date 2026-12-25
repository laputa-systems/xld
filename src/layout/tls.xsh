##! Where the thread pointer is. The PT_TLS segment is the template of every thread's block; each processor's psABI says
##! where the thread pointer stands against that block, and so what a thread-local symbol's offset from it is.

use src.contracts.abi
use src.contracts.plan
use src.contracts.request

# The distance from the start of the block to the thread pointer's word on arm64: two words, the thread control block.
const ARM64_BLOCK_HEADER = 16

pure align_up(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

pure align_down(value: Int, align: Int) -> Int {
  value / align * align
}

## The PT_TLS segment of a layout, or null when the output has no thread-local data.
export pure segment(layout: plan.Layout) -> plan.Segment? {
  for candidate in layout.segments {
    if candidate.kind == abi.PT_TLS { return candidate }
  }
  null
}

## The address the thread pointer would hold if the template were a thread's block. amd64 is variant 2: the pointer is past
## the end of the block, so offsets are negative. arm64 is variant 1: the block starts after a two-word header, so offsets
## are positive.
export pure thread_pointer(machine: request.Machine, template: plan.Segment) -> Int {
  match machine {
    request.Amd64 => align_up(template.address + template.memory_size, template.align)
    request.Arm64 => align_down(template.address - ARM64_BLOCK_HEADER, template.align)
  }
}

## The address that __tls_get_addr would return for offset 0: the start of the block.
export pure block_start(template: plan.Segment) -> Int {
  template.address
}
