use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.emit.digest
use src.linker.buildid

const AT = 10

pure holder(id: request.BuildId) -> plan.Resolution {
  let note = buildid.part(id).sections
  let null_section = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  plan.Resolution(objects: [object.Object(name: "<linker>",  machine: request.Amd64,  sections: [null_section] + note,  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[] for _ in note] + [[]]))], sites: {})
}

pure placed(id: request.BuildId) -> plan.Layout {
  let size = buildid.HEADER_SIZE + buildid.size(id)
  let chunk = plan.Chunk(name: buildid.SECTION, kind: abi.SHT_NOTE, flags: abi.SHF_ALLOC, align: 4, address: 4096, offset: AT, size: size, pieces: [plan.Piece(object: 0, section: 1, offset: 0)])
  plan.Layout(chunks: [chunk], segments: [], addresses: [], file_size: AT + size)
}

pure image_for(id: request.BuildId) -> Bytes {
  let note = buildid.part(id).sections[0].data
  bytes.concat([bytes.zero(AT)?, note, b"tail"])
}

pure stamped(id: request.BuildId, random: Bytes) -> Bytes {
  digest.stamp(id, holder(id), placed(id), image_for(id), random)?
}

test a_digest_fills_the_note_and_nothing_else {
  for id in [request.Md5, request.Sha1, request.Sha256] {
    let before = image_for(id)
    let after = stamped(id, b"")
    let size = buildid.size(id)
    let start = AT + buildid.HEADER_SIZE
    assert after.len() == before.len()
    assert after[..start] == before[..start]
    assert after[start + size..] == before[start + size..]
    let expected = match id {
      request.Md5 => before.md5().hex()
      request.Sha1 => before.sha1().hex()
      else => before.sha256().hex()
    }
    assert after[start..start + size].hex() == expected
  }
}

test the_identifier_follows_the_contents {
  let first = stamped(request.Sha1, b"")
  let other = digest.stamp(request.Sha1, holder(request.Sha1), placed(request.Sha1), bytes.concat([image_for(request.Sha1), b"x"]), b"")?
  assert first[AT + 16..AT + 36] != other[AT + 16..AT + 36]
  assert first == stamped(request.Sha1, b"")
}

test a_uuid_is_version_4_and_keeps_the_other_random_bytes {
  let random = bytes.from_ints([n + 160 for n in range(16)])?
  let made = stamped(request.Uuid, random)
  let id = made[AT + 16..AT + 32]
  assert id[..6] == random[..6]
  assert id.byte_at(6) == 64 + (random.byte_at(6) ?? 0).word_and(15)
  assert (id.byte_at(8) ?? 0).word_and(192) == 128
  assert id[9..] == random[9..]
}

test a_short_random_input_is_refused_for_a_uuid {
  let refused = digest.stamp(request.Uuid, holder(request.Uuid), placed(request.Uuid), image_for(request.Uuid), b"abc")
  assert refused is Err(_)
}

test a_given_id_is_left_as_the_note_holds_it {
  let id = request.Hex(b"\xde\xad\xbe\xef\x01")
  let made = stamped(id, b"")
  assert made == image_for(id)
  assert made[AT + 12..AT + 16] == b"GNU\0"
  assert made[AT + 16..AT + 21] == b"\xde\xad\xbe\xef\x01"
}

test no_id_leaves_the_image_alone {
  assert digest.stamp(request.NoId, holder(request.NoId), plan.Layout(chunks: [], segments: [], addresses: [], file_size: 0), b"abc", b"")? == b"abc"
}

test a_missing_note_is_refused_not_ignored {
  let empty = plan.Layout(chunks: [], segments: [], addresses: [], file_size: 0)
  assert digest.stamp(request.Sha1, holder(request.Sha1), empty, b"abc", b"") is Err(_)
}

test a_note_outside_the_image_is_refused {
  assert digest.stamp(request.Sha1, holder(request.Sha1), placed(request.Sha1), b"short", b"") is Err(_)
}

test a_stamp_placement_names_the_note_and_its_patch {
  let image = image_for(request.Sha1)
  let placement = digest.stamp_placement(request.Sha1, holder(request.Sha1), placed(request.Sha1), image, b"")?
  assert placement.at == AT + buildid.HEADER_SIZE
  assert placement.patch.len() == 20
  assert image.slice(placement.at, length: placement.patch.len()) != placement.patch
  let stamped = digest.stamp(request.Sha1, holder(request.Sha1), placed(request.Sha1), image, b"")?
  assert stamped.slice(placement.at, length: placement.patch.len()) == placement.patch
  assert digest.stamp_placement(request.NoId, holder(request.NoId), plan.Layout(chunks: [], segments: [], addresses: [], file_size: 0), b"abc", b"")?.at == -1
  let given = request.Hex(b"\xde\xad")
  assert digest.stamp_placement(given, holder(given), placed(given), image_for(given), b"")?.at == -1
  let empty = plan.Layout(chunks: [], segments: [], addresses: [], file_size: 0)
  assert digest.stamp_placement(request.Sha1, holder(request.Sha1), empty, b"abc", b"") is Err(_)
  assert digest.stamp_placement(request.Sha1, holder(request.Sha1), placed(request.Sha1), b"short", b"") is Err(_)
  assert digest.stamp_placement(request.Uuid, holder(request.Uuid), placed(request.Uuid), image_for(request.Uuid), b"abc") is Err(_)
}
