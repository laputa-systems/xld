use src.contracts.failure
use src.contracts.request
use src.elf.object
use tests.elf.build

# A broken object must be an Ok or an Err. A runtime error stops the test, so reaching the end is the check.
const VALUES = [0, 1, 127, 128, 255]

type Tally = {accepted: Int, refused: Int}

pure with_byte(data: Bytes, at: Int, value: Int) -> Bytes {
  bytes.concat([data[..at], bytes.from_ints([value])?, data[at + 1..]])
}

pure outcome(data: Bytes) -> Bool {
  match object.parse("fuzz.o", data, request.Limits()) {
    Ok(_) => true
    Err(_) => false
  }
}

pure flipped(built: build.Built) -> Tally {
  var tally = Tally(accepted: 0, refused: 0)
  for at in built.hot {
    for value in VALUES {
      if outcome(with_byte(built.data, at, value)) { tally.accepted += 1 } else { tally.refused += 1 }
    }
  }
  tally
}

test no_byte_of_the_headers_or_tables_gives_a_runtime_error {
  let plain = flipped(build.file(build.sample_spec(false)))
  assert plain.refused > 0
  assert plain.accepted > 0
}

test no_byte_of_an_object_with_extended_numbering_gives_a_runtime_error {
  let extended = flipped(build.file(build.sample_spec(true)))
  assert extended.refused > 0
  assert extended.accepted > 0
}

test every_truncation_is_refused {
  for spec in [build.sample_spec(false), build.sample_spec(true)] {
    let data = build.file(spec).data
    for length in range(data.len()) {
      assert !outcome(data[..length]), f"{length} of {data.len()} bytes were accepted"
    }
  }
}

test the_untouched_samples_are_accepted {
  assert outcome(build.file(build.sample_spec(false)).data)
  assert outcome(build.file(build.sample_spec(true)).data)
}
