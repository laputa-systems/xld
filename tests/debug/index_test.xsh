use src.debug.dwarf
use src.debug.index
use src.debug.inputs
use src.debug.xxh3

test circular_shard_runs_keep_the_wrapped_tail_before_the_first_run {
  let wrapped = b"v107995"
  let first = b"v6961"
  assert xxh3.of(wrapped).word_and(16383) == 255
  assert xxh3.of(first).word_and(16383) == 10
  assert wrapped.len() > first.len()
  let records = [
    dwarf.name_record(xxh3.of(wrapped), 0, wrapped),
    dwarf.name_record(xxh3.of(first), 0, first),
  ]
  let units = inputs.Units(cus: [inputs.Compunit(offset: 0, size: 1, file: 0, shndx: 1, names: records)], tus: [], has_info: true)
  let prepared = index.prepare_index(units)?
  assert prepared.entries.len() == 2
  assert prepared.order == [0, 1]
}
