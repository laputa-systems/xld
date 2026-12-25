use src.contracts.abi
use src.contracts.failure
use src.contracts.request
use src.resolve.select as selection
use tests.archive.build as ar
use tests.elf.build

const LIMITS = request.Limits()

# What a test object does with a name.
type Role = {name: Str, kind: Str}

pure def(name: Str) -> Role { Role(name: name, kind: "def") }
pure weak(name: Str) -> Role { Role(name: name, kind: "weak") }
pure need(name: Str) -> Role { Role(name: name, kind: "need") }
pure maybe(name: Str) -> Role { Role(name: name, kind: "maybe") }
pure common(name: Str) -> Role { Role(name: name, kind: "common") }

# The symbol table entry of a role: global or weak, defined in .text, undefined, or common.
pure entry(role: Role, name_at: Int) -> Bytes {
  match role.kind {
    "def" => build.symbol(name_at, 18, 1, 0, 4)
    "weak" => build.symbol(name_at, 34, 1, 0, 4)
    "need" => build.symbol(name_at, 16, 0, 0, 0)
    "maybe" => build.symbol(name_at, 32, 0, 0, 0)
    else => build.symbol(name_at, 17, abi.SHN_COMMON, 8, 8)
  }
}

# An object whose global symbols are the roles.
pure object_of(roles: List[Role]) -> Bytes {
  let names = build.strings([bytes.from_text(role.name) for role in roles])
  var table = [build.symbol(0, 0, 0, 0, 0)]
  for index, role in roles { table += [entry(role, names.offsets[index])] }
  build.file(build.Spec(sections: [
    build.Section(name: b".text", kind: abi.SHT_PROGBITS, flags: 6, align: 4, data: b"\x90\x90\x90\x90"),
    build.Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 3, info: 1, data: bytes.concat(table)),
    build.Section(name: b".strtab", kind: abi.SHT_STRTAB, data: names.data),
  ])).data
}

type Member = {name: Str, roles: List[Role]}

pure member(name: Str, roles: List[Role]) -> Member { Member(name: name, roles: roles) }

pure padded(size: Int) -> Int { size + size % 2 }

# An archive of the members, with the symbol index when `indexed`.
pure packed(members: List[Member], indexed: Bool) -> Bytes {
  let bodies = [object_of(each.roles) for each in members]
  var names: List[Str] = []
  var owners: List[Int] = []
  for at, each in members {
    for role in each.roles {
      if role.kind == "def" or role.kind == "weak" or role.kind == "common" {
        names += [role.name]
        owners += [at]
      }
    }
  }
  # The member headers start after the index member, whose size does not depend on the offsets' values.
  let probe = ar.index_body(false, [0 for _ in owners], names)
  var start = 8
  if indexed { start += 60 + padded(probe.len()) }
  var offsets: List[Int] = []
  var at = start
  for body in bodies {
    offsets += [at]
    at += 60 + padded(body.len())
  }
  var parts: List[Bytes] = []
  if indexed { parts += [ar.member("/", ar.index_body(false, [offsets[owner] for owner in owners], names))] }
  for index, each in members { parts += [ar.member(each.name + "/", bodies[index])] }
  ar.whole(parts)
}

pure plain(name: Str, roles: List[Role]) -> selection.Source {
  selection.Source(name: name, data: object_of(roles))
}

pure library(name: Str, members: List[Member], indexed: Bool) -> selection.Source {
  selection.Source(name: name, data: packed(members, indexed))
}

# The names of the objects the link uses, in order.
pure chosen(sources: List[selection.Source]) -> List[Str] {
  match selection.select(sources, LIMITS) {
    Ok(objects) => [each.name for each in objects]
    Err(problem) => [f"error: {problem.message}"]
  }
}

test members_are_pulled_by_reachability_in_any_order {
  let members = [
    member("unused.o", [def("unused"), need("nowhere")]),
    member("second.o", [def("second")]),
    member("first.o", [def("first"), need("second")]),
  ]
  for indexed in [true, false] {
    let lib = library("lib.a", members, indexed)
    let main = plain("main.o", [def("main"), need("first")])
    assert chosen([main, lib]) == ["main.o", "lib.a(second.o)", "lib.a(first.o)"]
    assert chosen([lib, main]) == ["lib.a(second.o)", "lib.a(first.o)", "main.o"]
  }
}

test a_weak_reference_pulls_nothing {
  let lib = library("lib.a", [member("w.o", [def("w")])], true)
  assert chosen([plain("main.o", [def("main"), maybe("w")]), lib]) == ["main.o"]
}

test a_live_definition_keeps_the_member_out {
  let lib = library("lib.a", [member("s.o", [def("s")])], true)
  assert chosen([plain("main.o", [need("s")]), plain("early.o", [weak("s")]), lib]) == ["main.o", "early.o"]
  assert chosen([plain("main.o", [need("s")]), plain("late.o", [def("s")]), lib]) == ["main.o", "late.o"]
}

test a_member_defining_strongly_beats_one_defining_weakly {
  let lib = library("lib.a", [member("weak.o", [weak("x")]), member("strong.o", [def("x")])], true)
  assert chosen([plain("main.o", [need("x")]), lib]) == ["main.o", "lib.a(strong.o)"]
}

test the_first_of_equal_members_wins {
  let one = library("one.a", [member("x.o", [def("x")])], true)
  let two = library("two.a", [member("x.o", [def("x")])], true)
  assert chosen([plain("main.o", [need("x")]), two, one]) == ["main.o", "two.a(x.o)"]
}

test whole_archive_takes_every_member {
  let lib = selection.Source(name: "lib.a", data: packed([member("a.o", [def("a")]), member("b.o", [def("b")])], true), whole: true)
  assert chosen([plain("main.o", [def("main")]), lib]) == ["main.o", "lib.a(a.o)", "lib.a(b.o)"]
}

test a_common_reference_takes_a_definition_but_not_another_common {
  let defining = library("d.a", [member("d.o", [def("c")])], true)
  let common_only = library("c.a", [member("c.o", [common("c")])], true)
  assert chosen([plain("main.o", [common("c")]), defining]) == ["main.o", "d.a(d.o)"]
  assert chosen([plain("main.o", [common("c")]), common_only]) == ["main.o"]
  assert chosen([plain("main.o", [need("c")]), common_only]) == ["main.o", "c.a(c.o)"]
}

test start_lib_objects_are_lazy {
  let used = selection.Source(name: "used.o", data: object_of([def("u")]), lazy: true)
  let idle = selection.Source(name: "idle.o", data: object_of([def("i")]), lazy: true)
  assert chosen([plain("main.o", [need("u")]), idle, used]) == ["main.o", "used.o"]
}

test an_unneeded_member_is_never_read {
  # With an index, a member nothing needs is not parsed, so garbage in it is not noticed; whole-archive reads it.
  let junk = b"not an object at all"
  let good = ar.member("good.o/", object_of([def("g")]))
  let first = 8 + 60 + padded(ar.index_body(false, [0], ["g"]).len())
  let body = ar.whole([ar.member("/", ar.index_body(false, [first + 60 + padded(junk.len())], ["g"])), ar.member("junk.o/", junk), good])
  let lib = selection.Source(name: "lib.a", data: body)
  assert chosen([plain("main.o", [need("g")]), lib]) == ["main.o", "lib.a(good.o)"]
  let all = selection.Source(name: "lib.a", data: body, whole: true)
  assert chosen([plain("main.o", [def("main")]), all])[0].starts_with("error: ")
}

test a_thin_archive_reads_the_files_it_names {
  let listing = ar.thin([ar.header("x.o/", f"{object_of([def("x")]).len()}")])
  let thin = selection.Source(name: "t.a", data: listing, external: {"x.o": object_of([def("x")])})
  assert chosen([plain("main.o", [need("x")]), thin]) == ["main.o", "t.a(x.o)"]
  let missing = selection.Source(name: "t.a", data: listing)
  assert chosen([plain("main.o", [need("x")]), missing])[0].starts_with("error: ")
}

# The names the objects the link uses, with the command line referring to `referenced` and defining `defined`.
pure chosen_for(sources: List[selection.Source], referenced: List[Str], defined: List[Str]) -> List[Str] {
  match selection.select_with(sources, referenced, defined, LIMITS) {
    Ok(objects) => [each.name for each in objects]
    Err(problem) => [f"error: {problem.message}"]
  }
}

test an_undefined_name_on_the_command_line_pulls_a_member {
  let lib = library("lib.a", [member("p.o", [def("p"), need("q")]), member("q.o", [def("q")]), member("other.o", [def("other")])], true)
  assert chosen_for([plain("main.o", [def("main")]), lib], ["p"], []) == ["main.o", "lib.a(p.o)", "lib.a(q.o)"]
  assert chosen_for([plain("main.o", [def("main")]), lib], [], []) == ["main.o"]
}

test an_undefined_name_that_nothing_defines_pulls_nothing {
  let lib = library("lib.a", [member("p.o", [def("p")])], true)
  assert chosen_for([plain("main.o", [def("main")]), lib], ["nowhere"], []) == ["main.o"]
}

test a_name_the_command_line_defines_keeps_the_member_out {
  let lib = library("lib.a", [member("p.o", [def("p")])], true)
  assert chosen_for([plain("main.o", [need("p")]), lib], [], ["p"]) == ["main.o"]
  assert chosen_for([plain("main.o", [need("p")]), lib], [], []) == ["main.o", "lib.a(p.o)"]
}

test the_command_line_is_not_a_chosen_file {
  assert chosen_for([], ["x"], ["y"]) == []
}
