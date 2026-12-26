##! `--separate-debug-file`: the main file keeps the loaded sections and a `.gnu_debuglink`, the debug file holds the
##! section headers of the loaded sections as SHT_NOBITS, the debug sections, the symbol table and the same build ID.

use src.contracts.abi
use src.contracts.failure
use src.contracts.plan
use src.contracts.request
use src.elf.names as elfn
use src.emit.digest
use src.emit.image
use src.emit.pack
use src.emit.symbols
use src.linker.buildid

## The section the main file links its debug file with.
export const LINK_NAME = ".gnu_debuglink"
const LINK_ALIGN = 4
const HEADER_SIZE = 64
const PROGRAM_HEADER_SIZE = 56

## The bytes of the main image and of its debug file.
export type Split = {main: Bytes, debug: Bytes}

pure align_up(value: Int, align: Int) -> Int {
  let step = if align < 1 { 1 } else { align }
  (value + step - 1) / step * step
}

## The file name of a debug path: what `.gnu_debuglink` names, found beside the main file.
export pure base_name(target: Str) -> Str {
  var end = target.byte_len()
  while end > 0 and target.byte_at(end - 1) == 47 { end -= 1 }
  if end == 0 { return "" }
  var start = end
  while start > 0 and target.byte_at(start - 1) != 47 { start -= 1 }
  target.byte_slice(start, length: end - start)
}

## The size of a `.gnu_debuglink` section: the name and its NUL padded to a multiple of 4, then the CRC-32.
export pure link_size(name: Str) -> Int {
  align_up(elfn.encode(name).len() + 1, LINK_ALIGN) + 4
}

## The contents of `.gnu_debuglink`: the name, its NUL, zero padding and the 32-bit CRC of the debug file.
export pure link_contents(name: Str, crc: Int) -> Result[Bytes, failure.LinkError] {
  let label = elfn.encode(name)
  let padded = align_up(label.len() + 1, LINK_ALIGN)
  let zeros = pack.padding(padded - label.len() - 1)?
  Ok(bytes.concat([label, b"\0", zeros, pack.field(crc.word_and(4294967295), 4)?]))
}

## Where the debug file goes: the path given, or the output followed by `.dbg` when the option names none.
export pure path_of(output: Str, asked: Str?) -> Str? {
  if asked == null { return null }
  let value = asked ?? ""
  if value == "" { return output + ".dbg" }
  value
}

pure is_debug_chunk(chunk: plan.Chunk) -> Bool {
  chunk.flags.word_and(abi.SHF_ALLOC) == 0 and chunk.name.starts_with(".debug_")
}

pure content_end(layout: plan.Layout) -> Int {
  var edge = HEADER_SIZE + PROGRAM_HEADER_SIZE * layout.segments.len()
  for chunk in layout.chunks {
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 or chunk.kind == abi.SHT_NOBITS { continue }
    if chunk.offset + chunk.size > edge { edge = chunk.offset + chunk.size }
  }
  edge
}

pure repack_tail(layout: plan.Layout, chunks: List[plan.Chunk]) -> plan.Layout {
  var placed = chunks
  var cursor = content_end(layout)
  for index, chunk in placed {
    if chunk.flags.word_and(abi.SHF_ALLOC) != 0 { continue }
    if chunk.kind == abi.SHT_NOBITS { placed[index].offset = cursor; continue }
    let at = align_up(cursor, chunk.align)
    placed[index].offset = at
    cursor = at + chunk.size
  }
  {...layout, chunks: placed, file_size: cursor}
}

## The layout of the main file: the loaded sections and the sections that are not debug information, repacked.
export pure without_debug(layout: plan.Layout) -> plan.Layout {
  let kept = [chunk for chunk in layout.chunks if !is_debug_chunk(chunk)]
  repack_tail(layout, kept)
}

pure with_debuglink(layout: plan.Layout, name: Str) -> Result[plan.Layout, failure.LinkError] {
  let size = link_size(name)
  let chunk = plan.Chunk(name: LINK_NAME, kind: abi.SHT_PROGBITS, flags: 0, align: LINK_ALIGN, address: 0, offset: 0, size: size, pieces: [], contents: pack.padding(size)?)
  var chunks = layout.chunks + [chunk]
  let at = align_up(layout.file_size, LINK_ALIGN)
  chunks[chunks.len() - 1].offset = at
  Ok({...layout, chunks: chunks, file_size: at + size})
}

pure place_nobits(chunks: List[plan.Chunk]) -> List[plan.Chunk] {
  var placed = chunks
  var cursor = HEADER_SIZE
  for index, chunk in placed {
    if chunk.kind == abi.SHT_NOBITS {
      placed[index].offset = cursor
      continue
    }
    if chunk.offset > cursor { cursor = chunk.offset }
    cursor += chunk.size
  }
  placed
}

## The layout of the debug file: loaded sections become SHT_NOBITS placeholders, notes and debug sections keep their
## contents. The segments stay so that boundary symbols keep the main file's values; the image leaves them out.
export pure debug_file_layout(layout: plan.Layout) -> plan.Layout {
  var chunks: List[plan.Chunk] = []
  for chunk in layout.chunks {
    if is_debug_chunk(chunk) or chunk.kind == abi.SHT_NOTE {
      chunks += [chunk]
    } else {
      chunks += [{...chunk, kind: abi.SHT_NOBITS}]
    }
  }
  let packed = repack_tail(layout, chunks)
  {...packed, chunks: place_nobits(packed.chunks)}
}

pure write_chunk(image: Bytes, layout: plan.Layout, name: Str, data: Bytes) -> Result[Bytes, failure.LinkError] {
  var found: plan.Chunk? = null
  for chunk in layout.chunks {
    if chunk.name == name { found = chunk }
  }
  guard let chunk = found else { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{name} is not in the output")) }
  if data.len() != chunk.size or chunk.offset < 0 or chunk.offset + chunk.size > image.len() {
    return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"cannot place {name} in the output"))
  }
  Ok(bytes.concat([image[..chunk.offset], data, image[chunk.offset + chunk.size..]]))
}

## Copies the build ID note from the main image into the debug file, so both name the same build.
export pure share_build_id(main: Bytes, layout: plan.Layout, debug: Bytes) -> Result[Bytes, failure.LinkError] {
  for chunk in layout.chunks {
    if chunk.name != buildid.SECTION or chunk.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
    if chunk.offset < 0 or chunk.offset + chunk.size > main.len() or chunk.offset + chunk.size > debug.len() {
      return Err(failure.LinkError.Limit(limit: "build_id", message: "the build ID note is outside the output"))
    }
    return Ok(bytes.concat([debug[..chunk.offset], main[chunk.offset..chunk.offset + chunk.size], debug[chunk.offset + chunk.size..]]))
  }
  Ok(debug)
}

## Links the main image and writes the debug file it links to. The debug file's CRC-32 goes into `.gnu_debuglink`.
export pure split(resolution: plan.Resolution, layout: plan.Layout, machine: request.Machine, entry: Int, id: request.BuildId, random: Bytes, pie: Bool, strip_all: Bool, debug_path: Str, compression: request.DebugCompression = request.DebugPlain, rules: symbols.Rules = symbols.Rules(), gdb_index: Bytes? = null) -> Result[Split, failure.LinkError] {
  let name = base_name(debug_path)
  if name == "" { return Err(failure.LinkError.Usage(message: f"--separate-debug-file: {debug_path} names no file")) }
  let main_layout = with_debuglink(without_debug(layout), name)?
  let main_zero = image.image(resolution, main_layout, machine, entry, true, pie, compression: compression, rules: rules)?
  let main_stamped = digest.stamp(id, resolution, main_layout, main_zero, random)?
  let debug_plain = image.image(resolution, debug_file_layout(layout), machine, entry, strip_all, pie, debug_file: true, compression: compression, rules: rules, gdb_index: gdb_index)?
  let debug = share_build_id(main_stamped, main_layout, debug_plain)?
  let contents = link_contents(name, hash.crc32(debug))?
  let main = write_chunk(main_stamped, main_layout, LINK_NAME, contents)?
  Ok(Split(main: main, debug: debug))
}
