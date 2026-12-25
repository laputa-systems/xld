##! The `.note.gnu.build-id` section: the note header and room for the identifier.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.request

## The name of the note section, which src/emit/digest.xsh finds again after layout.
export const SECTION = ".note.gnu.build-id"
## The bytes before the identifier: name size, descriptor size, type and the name "GNU".
export const HEADER_SIZE = 16
const NT_GNU_BUILD_ID = 3

## The identifier's length in bytes. A digest is cut to the length the option names.
export pure size(id: request.BuildId) -> Int {
  match id {
    request.NoId => 0
    request.Md5 => 16
    request.Sha1 => 20
    request.Sha256 => 32
    request.Uuid => 16
    request.Hex(fixed) => fixed.len()
  }
}

pure word(value: Int) -> Bytes {
  match bytes.pack_le(value, 4) {
    Ok(packed) => packed
    Err(_) => b"\0\0\0\0"
  }
}

## The note with the identifier zeroed, or filled in when the option gives the bytes. Without an identifier there is no section.
## The descriptor is padded to 4 bytes as the note format asks; its size field stays the identifier's length.
export pure part(id: request.BuildId) -> linker.Part {
  let length = size(id)
  if length == 0 { return linker.Part(sections: [], symbols: [], relocations: []) }
  let content = match id {
    request.Hex(fixed) => fixed
    else => bytes.zero(length) ?? b""
  }
  let padding = (4 - length % 4) % 4
  let data = bytes.concat([word(4), word(length), word(NT_GNU_BUILD_ID), b"GNU\0", content, bytes.zero(padding) ?? b""])
  let note = object.Section(name: SECTION, kind: abi.SHT_NOTE, flags: abi.SHF_ALLOC, align: 4, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
  linker.Part(sections: [note], symbols: [], relocations: [[]])
}
