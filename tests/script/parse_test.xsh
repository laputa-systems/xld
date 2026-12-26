use src.contracts.failure
use src.elf.names as names
use src.script.expr
use src.script.parse

pure scan(text: Str) -> Result[List[parse.Located], failure.LinkError] {
  parse.parse("s.ld", bytes.from_text(text))
}

pure only(text: Str) -> Result[parse.Directive, failure.LinkError] {
  let found = scan(text)?
  if found.len() != 1 { return Err(failure.LinkError.Usage(message: f"expected one command in {text}")) }
  Ok(found[0].command)
}

# The message of a malformed script, or "" when it parses. Fails the test on any other kind of failure.
pure malformed(text: Str) -> Str {
  match scan(text) {
    Ok(_) => ""
    Err(failure.LinkError.Malformed {message: message, ..}) => message
    Err(other) => "not malformed: " + other.message
  }
}

# The feature a script is refused by, or "" when it parses.
pure refused(text: Str) -> Str {
  match scan(text) {
    Ok(_) => ""
    Err(failure.LinkError.Unsupported {feature: feature, ..}) => feature
    Err(other) => "not unsupported: " + other.message
  }
}

pure file(path: Str, as_needed: Bool, line: Int) -> parse.Member {
  parse.Member(source: parse.File(path), as_needed: as_needed, line: line)
}

pure literal(text: Str) -> Result[Int, failure.LinkError] {
  match only(f"PROVIDE(x = {text})")? {
    parse.Provide(_, expr.Num(value), _) => Ok(value)
    else => Err(failure.LinkError.Usage(message: f"{text} is not a number"))
  }
}

test a_libc_so_script_has_a_group_with_nested_as_needed {
  let text = "/* GNU ld script */\nOUTPUT_FORMAT(elf64-x86-64)\nGROUP ( /lib/libc.so.6 /usr/lib/libc_nonshared.a  AS_NEEDED ( /lib/ld-linux-x86-64.so.2 ) )\n"
  assert scan(text)? == [
    parse.Located(command: parse.OutputFormat(["elf64-x86-64"]), line: 2),
    parse.Located(command: parse.InputGroup([
      file("/lib/libc.so.6", false, 3),
      file("/usr/lib/libc_nonshared.a", false, 3),
      file("/lib/ld-linux-x86-64.so.2", true, 3),
    ]), line: 3),
  ]
}

test input_members_are_paths_sysroot_paths_and_libraries {
  let found = only("INPUT(a.o \"quoted name.o\" =/lib/x.a -lfoo)")?
  assert found == parse.Input([
    file("a.o", false, 1),
    file("quoted name.o", false, 1),
    parse.Member(source: parse.Sysroot("/lib/x.a"), as_needed: false, line: 1),
    parse.Member(source: parse.Library("foo"), as_needed: false, line: 1),
  ])
}

test as_needed_nests_and_ends_with_its_parenthesis {
  let found = only("INPUT(a AS_NEEDED(b AS_NEEDED(c) d) e)")?
  assert found == parse.Input([
    file("a", false, 1),
    file("b", true, 1),
    file("c", true, 1),
    file("d", true, 1),
    file("e", false, 1),
  ])
}

test thousands_of_nested_as_needed_do_not_recurse {
  let open = "AS_NEEDED(" .repeat(20000)?
  let close = ")".repeat(20000)?
  let found = only(f"INPUT({open}x{close})")?
  assert found == parse.Input([file("x", true, 1)])
}

test the_listed_commands_become_typed_directives {
  assert only("ENTRY(_start)")? == parse.Entry("_start")
  assert only("OUTPUT(a.out)")? == parse.Output("a.out")
  assert only("OUTPUT_ARCH(i386:x86-64)")? == parse.OutputArch("i386:x86-64")
  assert only("SEARCH_DIR(\"=/usr/lib\")")? == parse.SearchDir("=/usr/lib")
  assert only("EXTERN(foo bar \"baz\")")? == parse.Extern(["foo", "bar", "baz"])
  assert only("OUTPUT_FORMAT(elf64-x86-64, elf64-x86-64, elf64-x86-64)")? == parse.OutputFormat(["elf64-x86-64", "elf64-x86-64", "elf64-x86-64"])
  assert only("OUTPUT_FORMAT()")? == parse.OutputFormat([])
}

test semicolons_between_commands_are_dropped {
  let found = scan(";;ENTRY(a);\n;ENTRY(b)")?
  assert found == [parse.Located(command: parse.Entry("a"), line: 1), parse.Located(command: parse.Entry("b"), line: 2)]
}

test provide_takes_numbers_addr_sizeof_parentheses_and_a_left_to_right_chain {
  let text = "PROVIDE(a = 0x40 + (0x10 - 0xe));\nPROVIDE_HIDDEN(b = ADDR(.text) - 1 + SIZEOF(\"x y\"))"
  assert scan(text)? == [
    parse.Located(command: parse.Provide("a", expr.Add(expr.Num(64), expr.Sub(expr.Num(16), expr.Num(14))), false), line: 1),
    parse.Located(command: parse.Provide("b", expr.Add(expr.Sub(expr.Addr(".text"), expr.Num(1)), expr.Sizeof("x y")), true), line: 2),
  ]
}

test an_operator_glued_to_its_operand_is_one_word_as_in_the_donor {
  assert malformed("PROVIDE(s = ADDR(.text)+SIZEOF(.x))") == "s.ld:1: expected ')'"
  assert malformed("PROVIDE(s = 0x+10)") == "s.ld:1: malformed expression"
}

test numbers_are_unsigned_64_bit_in_hex_or_decimal {
  assert literal("0")? == 0
  assert literal("0x10")? == 16
  assert literal("0X1f")? == 31
  assert literal("010")? == 10
  assert literal("0xffffffffffffffff")? == -1
  assert literal("0x00000000000000000000ff")? == 255
  assert literal("0x8000000000000000")? == -9223372036854775807 - 1
  assert literal("9223372036854775807")? == 9223372036854775807
  assert literal("9223372036854775808")? == -9223372036854775807 - 1
  assert literal("9223372036854775810")? == -9223372036854775806
  assert literal("18446744073709551615")? == -1
  assert literal("18446744073709551614")? == -2
  assert literal("0000000000000000000000000000000000000042")? == 42
}

test numbers_that_do_not_fit_or_are_not_numbers_are_malformed {
  for text in ["0x", "0x10000000000000000", "18446744073709551616", "99999999999999999999999", "-1", "+1", "1_0", "0xg", "1K", "abc", "\"5\""] {
    assert malformed(f"PROVIDE(x = {text})") == "s.ld:1: malformed expression", text
  }
}

test provide_needs_a_name_an_equals_and_a_closing_parenthesis {
  assert malformed("PROVIDE(= 1)") == "s.ld:1: expected symbol name"
  assert malformed("PROVIDE((x = 1)") == "s.ld:1: expected symbol name"
  assert malformed("PROVIDE(") == "s.ld:1: expected symbol name, but got EOF"
  assert malformed("PROVIDE x") == "s.ld:1: expected '('"
  assert malformed("PROVIDE(x 1)") == "s.ld:1: expected '='"
  assert malformed("PROVIDE(x = 1") == "s.ld:1: expected ')', but got EOF"
  assert malformed("PROVIDE(x = )") == "s.ld:1: malformed expression"
  assert malformed("PROVIDE(x = ADDR())") == "s.ld:1: expected section name"
  assert malformed("PROVIDE(x = ADDR(") == "s.ld:1: expected section name, but got EOF"
  assert malformed("PROVIDE(x = (1)") == "s.ld:1: expected ')', but got EOF"
  assert malformed("PROVIDE(x = 1 +") == "s.ld:1: unexpected EOF in expression"
}

test expressions_are_bounded_in_nesting_and_length {
  let deep = "(".repeat(100)?
  match scan(f"PROVIDE(x = {deep}1)") {
    Err(failure.LinkError.Limit {limit: limit, ..}) => assert limit == "script_expression_depth"
    else => assert false, "deep parentheses were accepted"
  }
  let long = "1 + ".repeat(5000)?
  match scan(f"PROVIDE(x = {long}1)") {
    Err(failure.LinkError.Limit {limit: limit, ..}) => assert limit == "script_expression_size"
    else => assert false, "a long chain was accepted"
  }
}

test assignment_of_one_word_names_a_symbol_or_a_number {
  assert only("bar = foo;")? == parse.Assign("bar", parse.Symbol("foo"))
  assert only("bar = \"foo\" ;")? == parse.Assign("bar", parse.Symbol("foo"))
  assert only("bar = 0x10;")? == parse.Assign("bar", parse.Number(16))
}

test an_assignment_the_donor_cannot_read_is_malformed {
  assert malformed("bar=foo;") == "s.ld:1: unknown linker script token bar=foo"
  assert malformed("bar = foo + 1;") == "s.ld:1: unknown linker script token bar"
  assert malformed("bar = foo") == "s.ld:1: unknown linker script token bar"
  assert malformed("bar") == "s.ld:1: unknown linker script token bar"
  assert malformed("{") == "s.ld:1: unknown linker script token {"
  assert refused(". = 0x1000;") == "assignment to the location counter"
}

test version_keeps_its_body_and_the_line_numbers {
  let found = scan("\n\nVERSION {\n  V1 { global: a; extern \"C++\" { b; }; };\n}\nENTRY(x)")?
  assert found == [
    parse.Located(command: parse.Version("\n\n\n  V1 { global: a; extern \"C++\" { b; }; };\n"), line: 3),
    parse.Located(command: parse.Entry("x"), line: 6),
  ]
}

test version_needs_a_matching_brace {
  assert malformed("VERSION {") == "s.ld:1: expected '}', but got EOF"
  assert malformed("VERSION { v { a; }") == "s.ld:1: expected '}', but got EOF"
  assert malformed("VERSION ver { }") == "s.ld:1: expected '{'"
  assert only("VERSION {}")? == parse.Version("")
}

test sections_memory_and_phdrs_are_refused_by_name {
  assert refused("SECTIONS { .text : { *(.text) } }") == "SECTIONS"
  assert refused("ENTRY(a)\nMEMORY { ram : ORIGIN = 0, LENGTH = 1M }") == "MEMORY"
  assert refused("PHDRS { text PT_LOAD ; }") == "PHDRS"
  assert refused("INCLUDE other.ld") == "INCLUDE"
  assert refused("ASSERT(1, \"x\")") == "ASSERT"
  assert refused("TARGET(elf64-x86-64)") == "TARGET"
}

test a_refusal_names_the_file_and_line {
  match scan("# c\n\nSECTIONS {}") {
    Err(failure.LinkError.Unsupported {feature: feature, message: message, ..}) => {
      assert feature == "SECTIONS"
      assert message == "s.ld:3: unsupported: SECTIONS"
    }
    else => assert false, "SECTIONS was not refused"
  }
}

test comments_strings_and_whitespace_follow_the_donor_tokenizer {
  let text = "# one\n/* two\nthree */ ENTRY(\n\"a\nb\"\n)\n"
  assert scan(text)? == [parse.Located(command: parse.Entry("a\nb"), line: 3)]
  assert only("INPUT(\"/*\" a)")? == parse.Input([file("/*", false, 1), file("a", false, 1)])
  assert only("ENTRY(a#b\n)")? == parse.Entry("a")
}

test any_ascii_whitespace_including_vertical_tab_separates_words {
  let data = b"INPUT(\x0b/a.o\x0c\t\r\n /b.o)"
  assert parse.parse("s.ld", data)? == [parse.Located(command: parse.Input([file("/a.o", false, 1), file("/b.o", false, 2)]), line: 1)]
}

test errors_carry_the_line_of_the_offending_token {
  assert malformed("ENTRY(a)\n\n/* x */ INPUT(a") == "s.ld:3: expected ')', but got EOF"
  assert malformed("a\nENTRY b") == "s.ld:1: unknown linker script token a"
  assert malformed("ENTRY(a)\nENTRY b") == "s.ld:2: expected '('"
  assert malformed("\n\nENTRY(a b)") == "s.ld:3: expected ')'"
  assert malformed("ENTRY()") == "s.ld:1: expected a symbol name"
  assert malformed("ENTRY(") == "s.ld:1: expected a symbol name, but got EOF"
  assert malformed("INPUT(a AS_NEEDED b)") == "s.ld:1: expected '('"
  assert malformed("INPUT(a AS_NEEDED(b)") == "s.ld:1: expected ')', but got EOF"
  assert malformed("INPUT(-l)") == "s.ld:1: expected a file name"
  assert malformed("INPUT(\"\")") == "s.ld:1: expected a file name"
  assert malformed("INPUT(a ; b)") == "s.ld:1: expected a file name"
  assert malformed("EXTERN(a, b)") == "s.ld:1: expected a name"
}

test unclosed_comments_and_strings_are_malformed_at_their_start {
  assert malformed("ENTRY(a)\nVERSION { ver_x /*") == "s.ld:2: unclosed comment"
  assert malformed("/*/") == "s.ld:1: unclosed comment"
  assert malformed("\n\nENTRY(\"a") == "s.ld:3: unclosed string literal"
}

test a_word_that_is_not_utf8_keeps_its_bytes_through_the_token {
  let data = b"INPUT(\xff.o)"
  match parse.parse("s.ld", data) {
    Ok(commands) => {
      let member = match commands[0].command {
        parse.Input(found) => found[0],
        else => { assert false, "the command is not INPUT"; return }
      }
      let name = match member.source {
        parse.File(name) => name,
        else => { assert false, "the member is not a file"; return }
      }
      assert names.encode(name) == b"\xff.o"
    }
    Err(_) => assert false, "a non-UTF-8 word was refused"
  }
  match parse.parse("s.ld", b"VERSION { /* \xff */ }") {
    Ok(commands) => {
      let body = match commands[0].command {
        parse.Version(text) => text,
        else => { assert false, "the command is not VERSION"; return }
      }
      assert names.encode(body).find(b"\xff") != null
    }
    Err(_) => assert false, "a non-UTF-8 version body was refused"
  }
}

test every_prefix_of_a_script_parses_or_fails_cleanly {
  let text = "/* c */ OUTPUT_FORMAT(elf64-x86-64) GROUP(a AS_NEEDED(b) -lc =/x) ENTRY(s) EXTERN(a b) PROVIDE(p = (0x1 + ADDR(.t)) - SIZEOF(\"u\")) x = y; VERSION { v { global: f; }; }\n# end"
  var parsed = 0
  for end in range(text.byte_len() + 1) {
    match parse.parse("s.ld", bytes.from_text(text)[..end]) {
      Ok(_) => parsed += 1
      Err(_) => ()
    }
  }
  assert parsed > 0
  assert scan(text)?.len() == 7
}

test the_same_script_gives_the_same_commands {
  let text = "GROUP(a b) PROVIDE(x = 1 + 2) VERSION { v { a; }; }"
  assert scan(text)? == scan(text)?
}
