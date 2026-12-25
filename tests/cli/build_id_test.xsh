use src.cli.arguments
use src.contracts.request

pure id_of(argv: List[Str]) -> request.BuildId {
  match arguments.parse(argv + ["a.o"])? {
    arguments.Link(wanted) => wanted.build_id
    else => request.NoId
  }
}

pure refused(argv: List[Str]) -> Bool {
  arguments.parse(argv + ["a.o"]) is Err(_)
}

test every_form_selects_its_id {
  assert id_of([]) == request.NoId
  assert id_of(["--build-id"]) == request.Sha1
  assert id_of(["--build-id=none"]) == request.NoId
  assert id_of(["--build-id=md5"]) == request.Md5
  assert id_of(["--build-id=sha1"]) == request.Sha1
  assert id_of(["--build-id=sha256"]) == request.Sha256
  assert id_of(["--build-id=fast"]) == request.Sha256
  assert id_of(["--build-id=uuid"]) == request.Uuid
  assert id_of(["--build-id=0xDeadBeef"]) == request.Hex(b"\xde\xad\xbe\xef")
}

test a_later_option_overrides_an_earlier_one {
  assert id_of(["--build-id=md5", "--no-build-id"]) == request.NoId
  assert id_of(["--no-build-id", "--build-id"]) == request.Sha1
}

test a_bad_value_is_refused {
  assert refused(["--build-id=sha512"])
  assert refused(["--build-id="])
  assert refused(["--build-id=0x"])
  assert refused(["--build-id=0xabc"])
  assert refused(["--build-id=0xgg"])
}
