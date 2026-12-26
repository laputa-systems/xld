use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.elf.shared as elfshared
use src.io.inputs
use src.linker.versioning
use src.resolve.needed
use src.resolve.select as selection

pure symbol(name: Str, defined: Bool, bind: Int = abi.STB_GLOBAL) -> elfshared.Symbol {
  elfshared.Symbol(
    name: name, version: "", default_version: false, hidden: false, value: 0, size: 0,
    kind: 2, bind: bind, visibility: 0, undefined: !defined, align: 1, writable: false,
  )
}

pure library(name: Str, symbols: List[elfshared.Symbol], needed: List[Str] = []) -> elfshared.Library {
  elfshared.Library(name: name, soname: name, needed: needed, audit: "", machine: request.Amd64, symbols: symbols)
}

pure input(path: Str, symbols: List[elfshared.Symbol], as_needed: Bool = true, order: Int = 0, needed: List[Str] = []) -> inputs.DynamicInput {
  inputs.DynamicInput(path: path, library: library(path, symbols, needed), searched: true, as_needed: as_needed, order: order)
}

pure reference(name: Str, bind: Int = abi.STB_GLOBAL) -> object.Object {
  let symbol = object.Symbol(name: name, value: 0, size: 0, bind: bind, kind: 0, visibility: 0, place: object.Undefined)
  object.Object(name: "a.o",  machine: request.Amd64,  sections: [],  symbols: object.columns_of_symbols([symbol]),  first_global: 0,  relocations: [])
}

pure kept_names(kept: List[inputs.DynamicInput]) -> List[Str] {
  [versioning.library_name(item) for item in kept]
}

test an_as_needed_library_stays_when_an_object_refers_to_it {
  let foo = input("libfoo.so", [symbol("fn1", true)])
  let bar = input("libbar.so", [symbol("fn2", true)], order: 1)
  assert kept_names(needed.select_needed([reference("fn1")], {}, [foo, bar])) == ["libfoo.so"]
}

test a_weak_object_reference_still_keeps_the_library {
  let foo = input("libfoo.so", [symbol("fn1", true)])
  let bar = input("libbar.so", [symbol("fn2", true)], order: 1)
  let wanted = reference("fn1", bind: abi.STB_WEAK)
  assert kept_names(needed.select_needed([wanted], {}, [foo, bar])) == ["libfoo.so"]
}

test no_as_needed_keeps_every_library {
  let foo = input("libfoo.so", [symbol("fn1", true)], as_needed: false)
  let bar = input("libbar.so", [symbol("fn2", true)], as_needed: false, order: 1)
  assert kept_names(needed.select_needed([reference("fn1")], {}, [foo, bar])) == ["libfoo.so", "libbar.so"]
}

test a_definition_in_the_objects_does_not_need_the_library {
  let foo = input("libfoo.so", [symbol("fn1", true)])
  let sites: Map[plan.Site] = {fn1: plan.Site(object: 1, symbol: 0)}
  assert needed.select_needed([reference("fn1")], sites, [foo]).is_empty()
}

test an_underlinked_needed_library_pulls_its_dependency {
  let bar = input("libbar.so", [symbol("fn1", false), symbol("fn2", true)])
  let foo = input("libfoo.so", [symbol("fn1", true)], order: 1)
  assert kept_names(needed.select_needed([reference("fn2")], {}, [bar, foo])) == ["libbar.so", "libfoo.so"]
}

test a_dependency_listed_in_dt_needed_does_not_keep_it {
  let baz = input("libbaz.so", [symbol("fn2", false), symbol("fn3", true)], needed: ["libbar.so"])
  let bar = input("libbar.so", [symbol("fn2", true)], order: 1)
  assert kept_names(needed.select_needed([reference("fn3")], {}, [baz, bar])) == ["libbaz.so"]
}

test a_weak_reference_from_a_shared_library_does_not_pull_a_dependency {
  let bar = input("libbar.so", [symbol("fn1", false, bind: abi.STB_WEAK), symbol("fn2", true)])
  let foo = input("libfoo.so", [symbol("fn1", true)], order: 1)
  assert kept_names(needed.select_needed([reference("fn2")], {}, [bar, foo])) == ["libbar.so"]
}

test claims_take_the_strongest_then_earliest_definition {
  let weak = input("libweak.so", [symbol("fn1", true, bind: abi.STB_WEAK)], order: 0)
  let strong = input("libstrong.so", [symbol("fn1", true)], order: 1)
  let claims = needed.claims([weak, strong])
  let claim = claims.get("fn1") ?? selection.LibraryClaim(rank: 0, order: 0)
  assert claim.rank == 3
  assert claim.order == 1
  let later = input("liblater.so", [symbol("fn2", true)], order: 2)
  let earlier = input("libearlier.so", [symbol("fn2", true)], order: 1)
  let ordered = needed.claims([later, earlier])
  let chosen = ordered.get("fn2") ?? selection.LibraryClaim(rank: 0, order: 0)
  assert chosen.order == 1
}

test a_weak_definition_does_not_win_a_claim_against_a_strong_one {
  let strong = input("libstrong.so", [symbol("fn1", true)], order: 1)
  let weak = input("libweak.so", [symbol("fn1", true, bind: abi.STB_WEAK)], order: 0)
  let claim = needed.claims([weak, strong]).get("fn1") ?? selection.LibraryClaim(rank: 0, order: 0)
  assert claim.rank == 3
  assert claim.order == 1
}

test a_needed_name_uses_the_soname_then_the_file_name {
  let with_soname = inputs.DynamicInput(path: "lib/libfoo.so.1", library: library("libfoo.so.1", []), searched: false, as_needed: false, order: 0)
  assert versioning.library_name(with_soname) == "libfoo.so.1"
  let without = inputs.DynamicInput(
    path: "dir/libbar.so",
    library: elfshared.Library(name: "dir/libbar.so", soname: null, needed: [], audit: "", machine: request.Amd64, symbols: []),
    searched: true, as_needed: false, order: 0,
  )
  assert versioning.library_name(without) == "libbar.so"
  let direct = inputs.DynamicInput(
    path: "dir/libbar.so",
    library: elfshared.Library(name: "dir/libbar.so", soname: null, needed: [], audit: "", machine: request.Amd64, symbols: []),
    searched: false, as_needed: false, order: 0,
  )
  assert versioning.library_name(direct) == "dir/libbar.so"
}
