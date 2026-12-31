##! Fills in a build id that depends on the finished image.

use src.contracts.failure
use src.contracts.plan
use src.contracts.request
use src.linker.buildid

pure of_image(id: request.BuildId, image: Bytes) -> Result[Bytes, failure.LinkError] {
  let text = match id {
    request.Md5 => image.md5().base64()
    request.Sha1 => image.sha1().base64()
    else => image.sha256().base64()
  }
  match text.base64_decode() {
    Ok(raw) => Ok(raw[..buildid.size(id)])
    Err(_) => Err(failure.LinkError.Limit(limit: "digest", message: "cannot read a digest back"))
  }
}

# A version 4 UUID: the version and variant bits are set on random bytes.
pure uuid_of(random: Bytes) -> Result[Bytes, failure.LinkError] {
  if random.len() < 16 { return Err(failure.LinkError.Limit(limit: "uuid", message: "not enough random bytes for a UUID")) }
  let version = (random.byte_at(6) ?? 0).word_and(15).word_or(64)
  let variant = (random.byte_at(8) ?? 0).word_and(63).word_or(128)
  match bytes.from_ints([version, variant]) {
    Ok(changed) => Ok(bytes.concat([random[..6], changed[..1], random[7..8], changed[1..2], random[9..16]]))
    Err(_) => Err(failure.LinkError.Limit(limit: "uuid", message: "cannot build a UUID"))
  }
}

## Replaces the bytes at offset in image with id.
export pure place(image: Bytes, offset: Int, id: Bytes) -> Result[Bytes, failure.LinkError] {
  if offset < 0 or offset + id.len() > image.len() { return Err(failure.LinkError.Limit(limit: "build_id", message: "the build ID note is outside the output")) }
  Ok(bytes.concat([image[..offset], id, image[offset + id.len()..]]))
}

## The identifier a note holds: the fixed bytes, the digest of image with its note zeroed, or the UUID from random.
export pure note_bytes(id: request.BuildId, image: Bytes, random: Bytes) -> Result[Bytes, failure.LinkError] {
  match id {
    request.NoId => Ok(b"")
    request.Hex(fixed) => Ok(fixed)
    request.Uuid => uuid_of(random)
    else => of_image(id, image)?
  }
}

## Where the identifier goes and the bytes that fill it; at is -1 when the image keeps its note.
export type Placement = {at: Int = -1, patch: Bytes = b""}

## Where the note's identifier lies and the bytes that replace it, with at -1 when the image keeps its note.
## A digest is cut to the size the option names; the identifier is opaque, so it need not match the donor's hash,
## only change with the contents. random is the entropy for `uuid` and is not read otherwise.
export pure stamp_placement(id: request.BuildId, resolution: plan.Resolution, layout: plan.Layout, image: Bytes, random: Bytes) -> Result[Placement, failure.LinkError] {
  if id == request.NoId { return Ok(Placement()) }
  var offset: Int? = null
  for chunk in layout.chunks {
    for piece in chunk.pieces {
      let unit = resolution.objects[piece.object]
      if unit.name == "<linker>" and unit.sections[piece.section].name == buildid.SECTION { offset = chunk.offset + piece.offset + buildid.HEADER_SIZE }
    }
  }
  if offset == null { return Err(failure.LinkError.Limit(limit: "build_id", message: "the build ID note was not laid out")) }
  if id is request.Hex(_) { return Ok(Placement()) }
  let at = offset ?? 0
  let patch = match id {
    request.Uuid => uuid_of(random)?
    else => of_image(id, image)?
  }
  if at < 0 or at + patch.len() > image.len() { return Err(failure.LinkError.Limit(limit: "build_id", message: "the build ID note is outside the output")) }
  Ok(Placement(at: at, patch: patch))
}

## Writes the identifier into the note of a finished image. The image holds zeros there, so the digest does not depend on its own result.
## The digest is MD5, SHA-1 or SHA-256 of the whole file, cut to the size the option names; the identifier is opaque, so it need not
## match the donor's hash, only change with the contents. random is the entropy for `uuid` and is not read otherwise.
export pure stamp(id: request.BuildId, resolution: plan.Resolution, layout: plan.Layout, image: Bytes, random: Bytes) -> Result[Bytes, failure.LinkError] {
  let placement = stamp_placement(id, resolution, layout, image, random)?
  if placement.at < 0 { return Ok(image) }
  place(image, placement.at, placement.patch)
}
