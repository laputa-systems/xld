##! The `.note.package` section: a packaging metadata string for tools such as dpkg and rpm.
##! Donor: mold elf/chunks/note_package.rs.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object

## The name of the note section the donor writes.
export const SECTION = ".note.package"
const NT_FDO_PACKAGING_METADATA = 3405650558
const HEADER_SIZE = 16

pure word(value: Int) -> Bytes {
  match bytes.pack_le(value, 4) {
    Ok(packed) => packed
    Err(_) => b"\0\0\0\0"
  }
}

pure align_to(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

## The note section for the decoded metadata, or a part with no section when there is none. The note's descriptor is
## the metadata bytes and a NUL terminator, with the section padded to four bytes and the descriptor size counting the
## padding, as the donor writes it.
export pure part(metadata: Bytes?) -> linker.Part {
  let content = metadata ?? b""
  if content.len() == 0 { return linker.Part(sections: [], symbols: [], relocations: []) }
  let size = align_to(content.len() + 17, 4)
  let tail = size - HEADER_SIZE - content.len() - 1
  let padding = match bytes.zero(tail) {
    Ok(zeros) => zeros
    Err(_) => b""
  }
  let data = bytes.concat([word(4), word(size - HEADER_SIZE), word(NT_FDO_PACKAGING_METADATA), b"FDO\0", content, b"\0", padding])
  let note = object.Section(name: SECTION, kind: abi.SHT_NOTE, flags: abi.SHF_ALLOC, align: 4, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
  linker.Part(sections: [note], symbols: [], relocations: [[]])
}
