##! Semantic guards for the XSH forms whose frame and copy costs are reported to the XSH lane.
##! Any runtime change that makes these helpers or indexed stores cheaper must keep these results.

enum E { A, B }

pure early_return(x: Int) -> Bool { if x == 1 { return true }; x == 2 }

pure binary(x: Int) -> Bool { x == 1 or x == 2 }

pure enum_match_bool(e: E) -> Bool { match e { A => true, B => false } }

pure enum_match_or(e: E, x: Int) -> Bool { match e { A => x == 1 or x == 2, B => false } }

pure payload_match(tag: E, values: List[Bool]) -> Bool { match tag { A => values[0], B => values[1] } }

test early_return_helpers_keep_predicate_values {
  for x in [0, 1, 2, 3, -1, 100] {
    assert early_return(x) == binary(x)
  }
}

test enum_matches_keep_their_arm_values {
  assert enum_match_bool(A)
  assert !enum_match_bool(B)
  assert enum_match_or(A, 1)
  assert enum_match_or(A, 2)
  assert !enum_match_or(A, 3)
  assert !enum_match_or(B, 1)
  assert payload_match(A, [true, false])
  assert !payload_match(B, [true, false])
}

test indexed_list_writes_stay_visible_and_do_not_alias {
  var list = [1, 2, 3]
  let copy = list
  list[0] = 9
  list[2] += 10
  assert list[0] == 9
  assert list[2] == 13
  assert list[1] == 2
  assert copy[0] == 1 and copy[2] == 3
  assert list.len() == 3
}

test indexed_writes_in_a_loop_keep_order_and_bounds {
  var slots = [0 for _ in range(8)]
  var offsets = [0 for _ in range(8)]
  for index in range(64) {
    let at = index % 8
    slots[at] = index
    offsets[at] += 1
  }
  for at in range(8) {
    assert slots[at] == 56 + at
    assert offsets[at] == 8
  }
}

test map_inserts_and_overwrites_keep_count_and_values {
  var map: Map[Int, Int] = {}
  for i in range(100) { map[i] = i * 2 }
  for i in range(100) { map[i] = i * 3 }
  assert map.len() == 100
  assert (map.get(7) ?? -1) == 21
  assert (map.get(100) ?? -1) == -1
}
