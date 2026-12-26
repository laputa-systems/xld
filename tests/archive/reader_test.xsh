use src.archive.reader
use src.contracts.failure
use src.elf.names as names
use tests.archive.build

pure is_malformed(result: Result[List[reader.Member], failure.LinkError]) -> Bool {
  match result {
    Err(failure.LinkError.Malformed {..}) => true
    else => false
  }
}

pure index_malformed(result: Result[List[reader.Entry]?, failure.LinkError]) -> Bool {
  match result {
    Err(failure.LinkError.Malformed {..}) => true
    else => false
  }
}

test empty_archive_has_no_members_and_no_index {
  let data = build.whole([])
  assert reader.members("a.a", data)?.is_empty()
  assert reader.symbol_index("a.a", data)? == null
}

test one_member_with_its_name_offset_and_data {
  let data = build.whole([build.member("foo.o/", b"abcd")])
  let found = reader.members("a.a", data)?
  assert found.len() == 1
  assert found[0].name == "foo.o"
  assert found[0].offset == 8
  assert found[0].size == 4
  assert found[0].data == b"abcd"
  assert !found[0].external
}

test two_members_and_odd_size_padding {
  let data = build.whole([build.member("a.o/", b"abc"), build.member("b.o/", b"xy")])
  let found = reader.members("a.a", data)?
  assert found.len() == 2
  assert found[0].data == b"abc"
  assert found[1].offset == 8 + 60 + 4
  assert found[1].data == b"xy"
}

test a_last_odd_member_without_its_pad_byte_is_read {
  let data = bytes.concat([build.whole([]), build.header("a.o/", "3"), b"abc"])
  assert reader.members("a.a", data)?[0].data == b"abc"
}

test long_names_come_from_the_name_table {
  let table = b"first_long_name.o/\nsecond.o/\n"
  let data = build.whole([
    build.member("//", table),
    build.member("/0", b"1"),
    build.member("/19", b"22"),
  ])
  let found = reader.members("a.a", data)?
  assert found.len() == 2
  assert found[0].name == "first_long_name.o"
  assert found[1].name == "second.o"
}

test bsd_names_are_the_first_bytes_of_the_contents {
  let data = build.whole([build.member("#1/9", bytes.concat([b"long_name", b"DATA"]))])
  let found = reader.members("a.a", data)?
  assert found[0].name == "long_name"
  assert found[0].data == b"DATA"
  assert found[0].size == 4
}

test bsd_symbol_tables_are_not_members {
  let data = build.whole([
    build.member("#1/20", bytes.concat([b"__.SYMDEF SORTED\0\0\0\0", b"zzzz"])),
    build.member("a.o/", b"ab"),
  ])
  let found = reader.members("a.a", data)?
  assert found.len() == 1
  assert found[0].name == "a.o"
}

test thin_members_are_external_and_have_no_data {
  let table = b"dir/long_member_name.o/\n"
  let data = build.thin([
    build.member("//", table),
    build.header("/0", "5000"),
    build.header("b.o/", "70"),
  ])
  let found = reader.members("a.a", data)?
  assert found.len() == 2
  assert found[0].name == "dir/long_member_name.o"
  assert found[0].external
  assert found[0].data.len() == 0
  assert found[0].size == 5000
  assert found[1].name == "b.o"
  assert found[1].offset == found[0].offset + 60
}

test gnu_index_is_read_and_not_a_member {
  let first = 8 + 60 + 24
  let body = build.index_body(false, [first, first], ["alpha", "beta"])
  let data = build.whole([build.member("/", body), build.member("a.o/", b"ab")])
  let found = reader.members("a.a", data)?
  assert found.len() == 1
  assert found[0].offset == 8 + 60 + body.len() + body.len() % 2
  let entries = reader.symbol_index("a.a", data)?
  let list = entries ?? []
  assert list.len() == 2
  assert list[0].symbol == "alpha"
  assert list[1].symbol == "beta"
  assert list[0].member_offset == first
}

test sym64_index_uses_eight_byte_integers {
  let body = build.index_body(true, [8 + 60 + 22], ["gamma"])
  let data = build.whole([build.member("/SYM64/", body), build.member("a.o/", b"ab")])
  assert reader.members("a.a", data)?.len() == 1
  let entries = reader.symbol_index("a.a", data)?
  let list = entries ?? []
  assert list[0].symbol == "gamma"
  assert list[0].member_offset == 8 + 60 + 22
}

test archive_without_an_index_gives_null {
  let data = build.whole([build.member("a.o/", b"ab")])
  assert reader.symbol_index("a.a", data)? == null
}

test bad_magic_is_malformed {
  assert is_malformed(reader.members("a.a", b"!<arcX>\n"))
  assert is_malformed(reader.members("a.a", b""))
}

test non_decimal_size_is_malformed {
  let data = build.whole([build.header("a.o/", "12x"), b"abcdefghijkl"])
  assert is_malformed(reader.members("a.a", data))
  assert is_malformed(reader.members("a.a", build.whole([build.header("a.o/", ""), b""])))
  assert is_malformed(reader.members("a.a", build.whole([build.header("a.o/", "-1"), b""])))
}

test member_past_the_end_is_malformed {
  assert is_malformed(reader.members("a.a", build.whole([build.header("a.o/", "10"), b"abc"])))
}

test truncated_header_is_malformed {
  let data = bytes.concat([build.whole([]), b"a.o/    "])
  assert is_malformed(reader.members("a.a", data))
}

test bad_header_end_is_malformed {
  let head = build.header("a.o/", "0")
  let broken = bytes.concat([head.slice(0, length: 58), b"xx"])
  assert is_malformed(reader.members("a.a", build.whole([broken])))
}

test long_name_past_its_table_is_malformed {
  let table = b"abc.o/\n"
  assert is_malformed(reader.members("a.a", build.whole([build.member("//", table), build.member("/99", b"")])))
  assert is_malformed(reader.members("a.a", build.whole([build.member("//", b"abc.o/"), build.member("/0", b"")])))
  assert is_malformed(reader.members("a.a", build.whole([build.member("/0", b"")])))
  assert is_malformed(reader.members("a.a", build.whole([build.member("//", table), build.member("/x", b"")])))
}

test bsd_name_longer_than_its_member_is_malformed {
  assert is_malformed(reader.members("a.a", build.whole([build.member("#1/9", b"abc")])))
}

test index_offset_that_is_not_a_member_is_malformed {
  let body = build.index_body(false, [9999], ["alpha"])
  let data = build.whole([build.member("/", body), build.member("a.o/", b"ab")])
  assert index_malformed(reader.symbol_index("a.a", data))
}

test index_offset_into_a_members_data_is_malformed {
  let body = build.index_body(false, [8 + 60 + 14 + 1], ["alpha"])
  let data = build.whole([build.member("/", body), build.member("a.o/", b"ab")])
  assert index_malformed(reader.symbol_index("a.a", data))
}

test truncated_or_oversized_index_is_malformed {
  assert index_malformed(reader.symbol_index("a.a", build.whole([build.member("/", b"\0\0")])))
  assert index_malformed(reader.symbol_index("a.a", build.whole([build.member("/", build.be(1000000, 4))])))
  let body = build.index_body(false, [68], ["alpha"])
  let cut = body.slice(0, length: body.len() - 1)
  assert index_malformed(reader.symbol_index("a.a", build.whole([build.member("/", cut), build.member("a.o/", b"ab")])))
  assert index_malformed(reader.symbol_index("a.a", build.whole([build.member("/SYM64/", build.be(100, 8))])))
}

test thin_long_name_offset_takes_the_leading_digits_of_its_field {
  let table = b"input\xff object.o/\n\n"
  let data = build.thin([
    build.member("//", table),
    build.header("/0             /", "2"),
  ])
  let found = reader.members("a.a", data)?
  assert found.len() == 1
  assert names.encode(found[0].name) == b"input\xff object.o"
  assert found[0].external
}
