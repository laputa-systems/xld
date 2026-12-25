##! Compresses `.debug_*` sections for output, wrapping them in an Elf64_Chdr header.
##!
##! A section whose compressed form is not smaller stays plain, as the donor keeps it.

use src.codec.deflate
use src.codec.zstd_writer
use src.contracts.abi
use src.contracts.failure
use src.contracts.request
use src.emit.pack

const COMPRESSION_HEADER_SIZE = 24
const ELFCOMPRESS_ZLIB = 1
const ELFCOMPRESS_ZSTD = 2

## Whether an output section is a debug section the option compresses.
export pure eligible(compression: request.DebugCompression, name: Str, kind: Int, flags: Int, size: Int) -> Bool {
  if compression == request.DebugPlain { return false }
  kind == abi.SHT_PROGBITS and size > 0 and flags.word_and(abi.SHF_ALLOC) == 0 and name.starts_with(".debug_")
}

## The header and compressed bytes of a section, or null when compression does not make it smaller.
## align is the section's original alignment, which the header records.
export pure encode(compression: request.DebugCompression, data: Bytes, align: Int, flags: Int) -> Result[Bytes?, failure.LinkError] {
  let payload = match compression {
    request.DebugZlib(level) => deflate.zlib(level, data)?
    request.DebugZstd(level) => zstd_writer.compress(level, data)?
    request.DebugPlain => b""
  }
  if payload.len() == 0 or COMPRESSION_HEADER_SIZE + payload.len() >= data.len() { return Ok(null) }
  let kind = match compression {
    request.DebugZlib(_) => ELFCOMPRESS_ZLIB
    request.DebugZstd(_) => ELFCOMPRESS_ZSTD
    request.DebugPlain => 0
  }
  let header = bytes.concat([
    pack.field(kind, 4)?, pack.field(0, 4)?, pack.field(data.len(), 8)?, pack.field(align, 8)?,
  ])
  Ok(bytes.concat([header, payload]))
}

## The section flags a compressed section carries.
export pure compressed_flags(flags: Int) -> Int {
  flags.word_or(abi.SHF_COMPRESSED)
}
