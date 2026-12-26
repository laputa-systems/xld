use src.codec.inflate
use src.codec.zstd
use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.elf.object as reader
use src.emit.compressed
use src.emit.image
use src.emit.relocatable

pure repeated_text() -> Bytes {
  bytes.from_ints([65 + index % 26 for index in range(2000)])?
}

test eligibility_is_debug_sections_without_shf_alloc {
  assert !compressed.eligible(request.DebugPlain, ".debug_info", abi.SHT_PROGBITS, 0, 100)
  assert compressed.eligible(request.DebugZlib(1), ".debug_info", abi.SHT_PROGBITS, 0, 100)
  assert compressed.eligible(request.DebugZstd(3), ".debug_foo", abi.SHT_PROGBITS, abi.SHF_MERGE, 100)
  assert !compressed.eligible(request.DebugZlib(1), ".text", abi.SHT_PROGBITS, 0, 100)
  assert !compressed.eligible(request.DebugZlib(1), ".debug_info", abi.SHT_PROGBITS, abi.SHF_ALLOC, 100)
  assert !compressed.eligible(request.DebugZlib(1), ".debug_info", abi.SHT_NOBITS, 0, 100)
  assert !compressed.eligible(request.DebugZlib(1), ".debug_info", abi.SHT_PROGBITS, 0, 0)
  assert !compressed.eligible(request.DebugZlib(1), ".zdebug_info", abi.SHT_PROGBITS, 0, 100)
  assert compressed.compressed_flags(abi.SHF_MERGE) == abi.SHF_MERGE + abi.SHF_COMPRESSED
}

test writes_a_zlib_section_with_a_compression_header {
  let data = repeated_text()
  let packed = compressed.encode(request.DebugZlib(6), data, 16, 0)? ?? b""
  assert packed.len() < data.len()
  assert bytes.unpack_le(packed, width: 4, offset: 0)? == 1
  assert bytes.unpack_le(packed, width: 4, offset: 4)? == 0
  assert bytes.unpack_le(packed, width: 8, offset: 8)? == data.len()
  assert bytes.unpack_le(packed, width: 8, offset: 16)? == 16
  assert inflate.zlib("t", packed.slice(24), data.len())? == data
}

test writes_a_zstd_section_with_a_compression_header {
  let text = repeated_text()
  let packed = compressed.encode(request.DebugZstd(3), text, 8, 0)? ?? b""
  assert packed.len() < text.len()
  assert bytes.unpack_le(packed, width: 4, offset: 0)? == 2
  assert bytes.unpack_le(packed, width: 4, offset: 4)? == 0
  assert bytes.unpack_le(packed, width: 8, offset: 8)? == text.len()
  assert bytes.unpack_le(packed, width: 8, offset: 16)? == 8
  assert zstd.decode("t", packed.slice(24), text.len())? == text
}

test keeps_sections_whose_compressed_form_is_not_smaller {
  let data = repeated_text()
  assert compressed.encode(request.DebugZlib(9), b"hi", 1, 0)? == null
  assert compressed.encode(request.DebugZstd(3), b"hi", 1, 0)? == null
  assert compressed.encode(request.DebugZlib(9), b"", 1, 0)? == null
  assert compressed.encode(request.DebugZstd(3), b"", 1, 0)? == null
  assert compressed.encode(request.DebugPlain, data, 1, 0)? == null
  let small = bytes.from_ints([1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3])?
  assert compressed.encode(request.DebugZlib(9), small, 1, 0)? != null
  let stored = compressed.encode(request.DebugZlib(0), b"hi", 1, 0)?
  assert stored != null
  assert (stored ?? b"").slice(24).len() > 2
}

pure section(name: Str, kind: Int, flags: Int, align: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

pure one_object(debug: Bytes, tiny: Bytes, alloc_debug: Bytes) -> object.Object {
  object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, b"\x90".repeat(16)?),
      section(".debug_info", abi.SHT_PROGBITS, 0, 4, debug),
      section(".debug_tiny", abi.SHT_PROGBITS, 0, 1, tiny),
      section(".debug_alloc", abi.SHT_PROGBITS, abi.SHF_ALLOC, 1, alloc_debug),
    ], 
    symbols: object.columns_of_symbols([object.Symbol(name: "", value: 0, size: 0, bind: 0, kind: 0, visibility: 0, place: object.Undefined)]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], [], [], [], []]), 
    groups: [], 
  )
}

pure round_trip(compression: request.DebugCompression, debug: Bytes) -> Result[object.Object, failure.LinkError] {
  let written = relocatable.combine([one_object(debug, b"ab", b"")], request.Amd64, request.Limits(), compression)?
  reader.parse("out.o", written, request.Limits())
}

pure named(unit: object.Object, name: Str) -> object.Section {
  for section in unit.sections {
    if section.name == name { return section }
  }
  section("", abi.SHT_NULL, 0, 1, b"")
}

test relocatable_output_round_trips_compressed_debug_sections {
  let debug = repeated_text()
  let zlib_unit = round_trip(request.DebugZlib(9), debug)?
  assert named(zlib_unit, ".debug_info").data == debug
  assert named(zlib_unit, ".debug_info").align == 4
  assert named(zlib_unit, ".debug_tiny").data == b"ab"
  let zstd_unit = round_trip(request.DebugZstd(3), debug)?
  assert named(zstd_unit, ".debug_info").data == debug
  assert named(zstd_unit, ".debug_info").align == 4
  let plain_unit = round_trip(request.DebugPlain, debug)?
  assert named(plain_unit, ".debug_info").data == debug
}

test relocatable_output_keeps_plain_sections_verbatim {
  let args = one_object(b"", b"ab", repeated_text())
  let zlib = relocatable.combine([args], request.Amd64, request.Limits(), request.DebugZlib(9))?
  let plain = relocatable.combine([args], request.Amd64, request.Limits(), request.DebugPlain)?
  assert zlib == plain
}

pure layout(chunks: List[plan.Chunk]) -> plan.Layout {
  plan.Layout(chunks: chunks, segments: [], addresses: [], file_size: 0)
}

test image_moves_later_sections_when_a_compressed_one_grows {
  let first = bytes.from_ints([1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3])?
  let second = bytes.from_ints([9, 9, 9, 9])?
  let chunks = [
    plan.Chunk(name: ".debug_a", kind: abi.SHT_PROGBITS, flags: 0, align: 4, address: 0, offset: 64, size: first.len(), pieces: [], contents: first),
    plan.Chunk(name: ".debug_b", kind: abi.SHT_PROGBITS, flags: 0, align: 4, address: 0, offset: 94, size: second.len(), pieces: [], contents: second),
  ]
  let resolution = plan.Resolution(objects: [], sites: {}, slots: {})
  let out = image.image(resolution, layout(chunks), request.Amd64, 0, true, false, false, request.DebugZlib(9))?
  let table = bytes.unpack_le(out, width: 8, offset: 40)?
  let first_header = table + 64
  let second_header = table + 128
  let first_offset = bytes.unpack_le(out, width: 8, offset: first_header + 24)?
  let first_size = bytes.unpack_le(out, width: 8, offset: first_header + 32)?
  let second_offset = bytes.unpack_le(out, width: 8, offset: second_header + 24)?
  let second_size = bytes.unpack_le(out, width: 8, offset: second_header + 32)?
  let first_flags = bytes.unpack_le(out, width: 8, offset: first_header + 8)?
  let second_flags = bytes.unpack_le(out, width: 8, offset: second_header + 8)?
  assert first_flags.word_and(abi.SHF_COMPRESSED) != 0
  assert second_flags.word_and(abi.SHF_COMPRESSED) == 0
  assert first_size > first.len()
  assert first_offset + first_size <= second_offset
  assert second_offset + second_size <= out.len()
  assert out.slice(second_offset, length: second_size) == second
}
