##! The policy that shapes program headers: page size, which sections share a segment and their flags, and the stack.
##! The rules follow the donor's to_phdr_flags, create_phdr and set_osec_offsets (MIT, mold).

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request

const DEFAULT_AMD64_PAGE = 4096
const DEFAULT_ARM64_PAGE = 65536
const HEADER_ALIGN = 8
const DEFAULT_SEPARATE = request.PagesOverlap

## The segment options a request asks for, before the machine's page size and input stack notes are applied.
export type Options = {
  max_page_size: Int? = null,
  separate_code: request.PageSplit = DEFAULT_SEPARATE,
  omagic: Bool = false,
  nmagic: Bool = false,
  rosegment: Bool = true,
  execute_only: Bool = false,
  z_execstack: Bool = false,
  z_stack_size: Int = 0,
  spare_program_headers: Int = 0,
  binary: Bool = false,
  relro: Bool = true,
  keep_text_prefix: Bool = false,
}

## The options with the effective page size and a nonnegative spare count.
export type Policy = {
  page: Int,
  separate_code: request.PageSplit,
  omagic: Bool,
  nmagic: Bool,
  rosegment: Bool,
  execute_only: Bool,
  z_execstack: Bool,
  z_stack_size: Int,
  spare_program_headers: Int,
  binary: Bool,
  relro: Bool,
  keep_text_prefix: Bool,
}

## Where the next segment's address and file offset go after a change of segment flags.
export type Advance = {address: Int, offset: Int}

pure default_page(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => DEFAULT_AMD64_PAGE
    request.Arm64 => DEFAULT_ARM64_PAGE
  }
}

pure align_up(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

pure usage(message: Str) -> failure.LinkError {
  failure.LinkError.Usage(message: message)
}

## Resolves options against the processor's default page size and checks the page size.
export pure policy(machine: request.Machine, options: Options) -> Result[Policy, failure.LinkError] {
  var page = default_page(machine)
  if options.max_page_size != null {
    let chosen = options.max_page_size ?? page
    if chosen < 1 or chosen.word_and(chosen - 1) != 0 {
      return Err(usage(f"-z max-page-size {chosen}: value must be a power of 2"))
    }
    page = chosen
  }
  let spare = if options.spare_program_headers > 0 { options.spare_program_headers } else { 0 }
  Ok(Policy(
    page: page,
    separate_code: options.separate_code,
    omagic: options.omagic,
    nmagic: options.nmagic,
    rosegment: options.rosegment,
    execute_only: options.execute_only,
    z_execstack: options.z_execstack,
    z_stack_size: options.z_stack_size,
    spare_program_headers: spare,
    binary: options.binary,
    relro: options.relro,
    keep_text_prefix: options.keep_text_prefix,
  ))
}

## The options a request asks for, with an executable stack forced on when execstack_if_needed and the inputs ask for one.
export pure for_request(wanted: request.Request, needs_execstack: Bool) -> Options {
  Options(
    max_page_size: wanted.z_max_page_size,
    separate_code: wanted.z_separate_code,
    omagic: wanted.omagic,
    nmagic: wanted.nmagic,
    rosegment: wanted.rosegment,
    execute_only: wanted.execute_only,
    z_execstack: wanted.z_execstack or (wanted.z_execstack_if_needed and needs_execstack),
    z_stack_size: wanted.z_stack_size,
    spare_program_headers: wanted.spare_program_headers,
    binary: wanted.oformat_binary,
    relro: wanted.z_relro ?? true,
    keep_text_prefix: wanted.z_keep_text_section_prefix,
  )
}

## Whether any input has a .note.GNU-stack section with the executable bit.
export pure needs_executable_stack(objects: List[object.Object]) -> Bool {
  for unit in objects {
    for section in unit.sections {
      if section.name == ".note.GNU-stack" and section.flags.word_and(abi.SHF_EXECINSTR) != 0 { return true }
    }
  }
  false
}

## Warnings for input files that ask for an executable stack while the request does not enable one.
export pure execstack_warnings(wanted: request.Request, objects: List[object.Object]) -> List[Str] {
  var lines: List[Str] = []
  if wanted.z_execstack or wanted.z_execstack_if_needed { return lines }
  for unit in objects {
    for section in unit.sections {
      if section.name == ".note.GNU-stack" and section.flags.word_and(abi.SHF_EXECINSTR) != 0 {
        lines += [f"{unit.name}: this file may cause a segmentation fault because it requires an executable stack. See https://github.com/rui314/mold/tree/main/docs/execstack.md for more info."]
      }
    }
  }
  lines
}

## The program header flags of a section with section_flags, as the donor's to_phdr_flags decides them.
export pure flags_of(section_flags: Int, policy: Policy) -> Int {
  if policy.omagic { return abi.PF_R + abi.PF_W + abi.PF_X }
  let write = section_flags.word_and(abi.SHF_WRITE) != 0
  var exec = section_flags.word_and(abi.SHF_EXECINSTR) != 0
  if exec and policy.execute_only { return abi.PF_X }
  if !write and !policy.rosegment { exec = true }
  var flags = abi.PF_R
  if write { flags = flags.word_or(abi.PF_W) }
  if exec { flags = flags.word_or(abi.PF_X) }
  flags
}

## The program header flags of a chunk.
export pure flags(chunk: plan.Chunk, policy: Policy) -> Int {
  flags_of(chunk.flags, policy)
}

## The program header flags of the file header's segment.
export pure header_flags(policy: Policy) -> Int {
  flags_of(abi.SHF_ALLOC, policy)
}

## The program header flags of a read-only note segment.
export pure note_flags(policy: Policy) -> Int {
  flags_of(abi.SHF_ALLOC, policy)
}

## Rejects --execute-only with a writable executable section, as the donor does.
export pure check(chunks: List[plan.Chunk], policy: Policy) -> Result[Unit, failure.LinkError] {
  if !policy.execute_only { return Ok(()) }
  for chunk in chunks {
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
    if chunk.flags.word_and(abi.SHF_EXECINSTR) != 0 and chunk.flags.word_and(abi.SHF_WRITE) != 0 {
      return Err(usage(f"--execute-only is not compatible with writable section: {chunk.name}"))
    }
  }
  Ok(())
}

## The address and file offset after a change from one segment's flags to another's.
export pure advance(previous: Int, next: Int, address: Int, offset: Int, policy: Policy) -> Advance {
  if policy.nmagic { return Advance(address: address, offset: offset) }
  let hard = match policy.separate_code {
    request.PagesSplitAll => true
    request.PagesSplitCode => (previous.word_and(abi.PF_X) != 0) != (next.word_and(abi.PF_X) != 0)
    else => false
  }
  if hard {
    return Advance(address: align_up(address, policy.page), offset: align_up(offset, policy.page))
  }
  if address % policy.page != 0 { return Advance(address: address + policy.page, offset: offset) }
  Advance(address: address, offset: offset)
}

## The PT_GNU_STACK marker segment: flags from -z execstack and size from -z stack-size.
export pure stack(policy: Policy) -> plan.Segment {
  let flags = if policy.z_execstack { abi.PF_R + abi.PF_W + abi.PF_X } else { abi.PF_R + abi.PF_W }
  plan.Segment(kind: abi.PT_GNU_STACK, flags: flags, offset: 0, address: 0, file_size: 0, memory_size: policy.z_stack_size, align: 1)
}

## The unused program header entries left for post-link tools.
export pure spares(policy: Policy) -> List[plan.Segment] {
  var found: List[plan.Segment] = []
  for _ in range(policy.spare_program_headers) {
    found += [plan.Segment(kind: 0, flags: 0, offset: 0, address: 0, file_size: 0, memory_size: 0, align: 0)]
  }
  found
}

## Whether any loadable segment is writable and executable and nonempty.
export pure has_rwx(segments: List[plan.Segment]) -> Bool {
  for segment in segments {
    if segment.kind == abi.PT_LOAD and segment.flags == abi.PF_R + abi.PF_W + abi.PF_X and segment.memory_size != 0 { return true }
  }
  false
}

## The alignment of a segment's first chunk when the output is not page aligned.
export pure initial_align(chunk: plan.Chunk, policy: Policy) -> Int {
  if policy.nmagic or policy.omagic { chunk.align } else { policy.page }
}

## The alignment the file header's segment starts with.
export pure header_align(policy: Policy) -> Int {
  if policy.nmagic or policy.omagic { HEADER_ALIGN } else { policy.page }
}
