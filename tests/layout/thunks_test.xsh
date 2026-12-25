use src.contracts.failure
use src.layout.thunks

const MIB = 1048576
const REACH = 134217728

pure sec(size: Int) -> thunks.Section {
  thunks.Section(size: size, align: 4)
}

pure call(section: Int, offset: Int, target_section: Int, target_offset: Int) -> thunks.Call {
  thunks.Call(section: section, offset: offset, target_section: target_section, target_offset: target_offset)
}

# The reach rule written out again, from the plan alone, so that a mistake in `verify` does not hide a mistake in `plan`.
pure all_in_reach(calls: List[thunks.Call], plan: thunks.Plan) -> Bool {
  for index, c in calls {
    let from = plan.offsets[c.section] + c.offset
    let to = plan.offsets[c.target_section] + c.target_offset
    match plan.routes[index] {
      thunks.Direct => {
        if to - from < 0 - REACH or to - from >= REACH { return false }
      }
      thunks.Via(group, entry) => {
        let g = plan.groups[group]
        let t = g.targets[entry]
        if t.section != c.target_section or t.offset != c.target_offset { return false }
        let at = g.offset + entry * 16
        if at % 16 != 0 or at - from < 0 - REACH or at - from >= REACH { return false }
      }
    }
  }
  true
}

pure planned(sections: List[thunks.Section], calls: List[thunks.Call]) -> thunks.Plan {
  thunks.plan(sections, calls)?
}

pure failure_text(sections: List[thunks.Section], calls: List[thunks.Call]) -> Str {
  match thunks.plan(sections, calls) {
    Ok(_) => "planned"
    Err(error) => error.message
  }
}

pure direct_count(plan: thunks.Plan) -> Int {
  var count = 0
  for route in plan.routes {
    if route is thunks.Direct { count += 1 }
  }
  count
}

test no_calls_needs_no_groups {
  let plan = planned([sec(10), thunks.Section(size: 7, align: 16), sec(3)], [])
  assert plan.offsets == [0, 16, 24]
  assert plan.size == 27
  assert plan.groups.is_empty()
}

test empty_input {
  let plan = planned([], [])
  assert plan.size == 0 and plan.groups.is_empty() and plan.routes.is_empty()
}

test near_calls_stay_direct {
  let calls = [call(0, 0, 1, 0), call(1, 4, 0, 8), call(0, 4, 0, 0)]
  let plan = planned([sec(16), sec(16)], calls)
  assert plan.routes == [thunks.Direct, thunks.Direct, thunks.Direct]
  assert plan.groups.is_empty()
}

# Alignment 1 so that sizes are exact distances.
pure raw(size: Int) -> thunks.Section {
  thunks.Section(size: size, align: 1)
}

test forward_distance_just_inside_is_direct {
  let calls = [call(0, 0, 2, 0)]
  let plan = planned([raw(4), raw(REACH - 5), raw(4)], calls)
  assert plan.offsets[2] == REACH - 1
  assert plan.routes == [thunks.Direct]
  assert plan.groups.is_empty()
}

test forward_distance_of_exactly_the_reach_needs_a_thunk {
  let calls = [call(0, 0, 2, 0)]
  let plan = planned([raw(4), raw(REACH - 4), raw(4)], calls)
  assert plan.routes == [thunks.Via(0, 0)]
  assert plan.groups.len() == 1
  assert plan.groups[0].before == 1 and plan.groups[0].offset == 16
  assert plan.groups[0].targets == [thunks.Target(section: 2, offset: 0)]
  # The group takes 16 bytes after section 0, and section 1 starts at the next multiple of 16 of its own alignment.
  assert plan.offsets == [0, 32, 32 + REACH - 4]
  assert all_in_reach(calls, plan)
}

test target_offset_moves_the_boundary {
  # The target section starts at REACH - 4 - 4 + 4 = REACH - 4, so the distance is REACH - 4 plus the target offset.
  let sections = [raw(4), raw(REACH - 8), raw(8)]
  let inside = planned(sections, [call(0, 0, 2, 0)])
  assert inside.offsets[2] == REACH - 4
  assert inside.routes == [thunks.Direct]
  let edge = planned(sections, [call(0, 0, 2, 3)])
  assert edge.routes == [thunks.Direct]
  let beyond = planned(sections, [call(0, 0, 2, 4)])
  assert beyond.routes == [thunks.Via(0, 0)]
  assert all_in_reach([call(0, 0, 2, 4)], beyond)
}

test backward_distance_of_exactly_the_reach_is_direct {
  # The call is at offset 0 of section 2 and the target at offset 0 of section 0, REACH bytes back.
  let calls = [call(2, 0, 0, 0)]
  let plan = planned([raw(4), raw(REACH - 4), raw(4)], calls)
  assert plan.offsets[2] == REACH
  assert plan.routes == [thunks.Direct]
  assert plan.groups.is_empty()
}

test backward_distance_one_more_needs_a_thunk {
  let sections = [raw(4), raw(REACH - 3), raw(4)]
  let calls = [call(2, 0, 0, 0)]
  let plan = planned(sections, calls)
  assert plan.routes.len() == 1 and !(plan.routes[0] is thunks.Direct)
  assert all_in_reach(calls, plan)
  assert thunks.verify(sections, calls, plan) is Ok(_)
}

test a_thunk_that_is_not_needed_is_dropped_and_sections_move_back {
  let plan = planned([sec(4), sec(100 * MIB), sec(4)], [call(0, 0, 1, 0), call(2, 0, 1, 0), call(0, 0, 2, 0)])
  assert plan.groups.is_empty()
  assert plan.offsets == [0, 4, 100 * MIB + 4]
}

test calls_to_the_same_target_share_an_entry {
  let calls = [call(0, 0, 3, 8), call(0, 4, 3, 8), call(0, 8, 3, 16), call(1, 4, 3, 8)]
  let sections = [sec(60 * MIB), sec(60 * MIB), sec(60 * MIB), sec(60 * MIB)]
  let plan = planned(sections, calls)
  assert all_in_reach(calls, plan)
  assert plan.groups.len() == 1
  assert plan.groups[0].targets == [thunks.Target(section: 3, offset: 8), thunks.Target(section: 3, offset: 16)]
  assert plan.routes == [thunks.Via(0, 0), thunks.Via(0, 0), thunks.Via(0, 1), thunks.Direct]
}

test a_later_batch_reuses_an_entry_it_can_reach {
  var sections: List[thunks.Section] = []
  for _ in range(40) { sections += [sec(10 * MIB)] }
  let calls = [call(0, 0, 20, 0), call(3, 0, 20, 0)]
  let plan = planned(sections, calls)
  assert all_in_reach(calls, plan)
  assert plan.groups.len() == 1
  assert plan.routes == [thunks.Via(0, 0), thunks.Via(0, 0)]
}

test a_group_follows_each_batch_of_32_mib {
  var sections: List[thunks.Section] = []
  for _ in range(40) { sections += [sec(10 * MIB)] }
  var calls: List[thunks.Call] = []
  for index in range(25) { calls += [call(index, 64, index + 15, 128)] }
  let plan = planned(sections, calls)
  assert all_in_reach(calls, plan)
  # Batches are three sections of 10 MiB; 25 callers fill nine of them.
  assert plan.groups.len() == 9
  var entries = 0
  for group in plan.groups {
    assert group.offset % 16 == 0
    entries += group.targets.len()
  }
  assert entries == 25
  # The group goes as far on as the first caller can still reach with 16 MiB to spare: after section 10, which ends at 110 MiB.
  assert plan.groups[0].before == 11
  assert plan.groups[1].before > plan.groups[0].before
}

test the_plan_is_deterministic {
  var sections: List[thunks.Section] = []
  for _ in range(24) { sections += [sec(25 * MIB)] }
  var calls: List[thunks.Call] = []
  for index in range(24) { calls += [call(index, 8, (index * 7 + 3) % 24, 12 * index)] }
  let first = planned(sections, calls)
  let second = planned(sections, calls)
  assert first == second
  assert all_in_reach(calls, first)
}

# Alignment can absorb the shift that dropping an entry causes, so distances are rechecked after the groups are settled.
test varied_alignments_and_sizes_always_verify {
  var seed = 12345
  for round in range(12) {
    var sections: List[thunks.Section] = []
    let count = 8 + round * 3
    for _ in range(count) {
      seed = (seed * 1103515245 + 12345) % 2147483648
      let size = (seed / 16) % (60 * MIB) + 4
      seed = (seed * 1103515245 + 12345) % 2147483648
      let shift = (seed / 16) % 17
      let align = 1.word_shl(shift)
      sections += [thunks.Section(size: size, align: align)]
    }
    var calls: List[thunks.Call] = []
    for _ in range(count * 6) {
      seed = (seed * 1103515245 + 12345) % 2147483648
      let from = (seed / 16) % count
      seed = (seed * 1103515245 + 12345) % 2147483648
      let to = (seed / 16) % count
      seed = (seed * 1103515245 + 12345) % 2147483648
      let at = ((seed / 16) % (sections[from].size / 4)) * 4
      seed = (seed * 1103515245 + 12345) % 2147483648
      let spot = (seed / 16) % (sections[to].size + 1)
      calls += [call(from, at, to, spot)]
    }
    match thunks.plan(sections, calls) {
      Ok(plan) => {
        assert all_in_reach(calls, plan), f"round {round}"
        assert thunks.verify(sections, calls, plan) is Ok(_)
      }
      Err(error) => {
        # A section longer than the reach can make a call inside it impossible; nothing else may fail.
        assert error is failure.LinkError.Overflow, f"round {round}: {error.message}"
      }
    }
  }
}

test a_call_inside_a_section_that_is_too_long_fails_naming_the_call {
  let message = failure_text([sec(REACH + 8)], [call(0, 0, 0, REACH + 4)])
  assert message == "call 0 from section 0+0 to section 0+134217732: the target is within the section but out of reach", message
}

test a_target_beyond_adrp_reach_is_refused_by_name {
  let message = failure_text([sec(4), sec(5 * 1024 * MIB), sec(4)], [call(0, 0, 2, 0)])
  assert message.starts_with("unsupported: thunk entry 0 of group 0 is "), message
}

test bad_input_is_rejected {
  assert "alignment 3" in failure_text([thunks.Section(size: 4, align: 3)], [])
  assert "size -1" in failure_text([thunks.Section(size: 0 - 1, align: 4)], [])
  assert "section 1, which does not exist" in failure_text([sec(8)], [call(1, 0, 0, 0)])
  assert "targets section 4" in failure_text([sec(8)], [call(0, 0, 4, 0)])
  assert "outside section 0" in failure_text([sec(8)], [call(0, 5, 0, 0)])
  assert "outside section 0" in failure_text([sec(8)], [call(0, 0, 0, 9)])
  assert "outside section 0" in failure_text([sec(8)], [call(0, 0 - 4, 0, 0)])
}

test verify_refuses_a_plan_that_lies {
  let sections = [sec(4), sec(REACH - 4), sec(4)]
  let calls = [call(0, 0, 2, 0)]
  let good = planned(sections, calls)
  assert thunks.verify(sections, calls, good) is Ok(_)
  # A far call marked direct.
  let direct = thunks.Plan(offsets: good.offsets, size: good.size, groups: good.groups, routes: [thunks.Direct])
  assert thunks.verify(sections, calls, direct) is Err(_)
  # An entry that serves another target.
  let other = thunks.Group(before: 1, offset: 16, targets: [thunks.Target(section: 2, offset: 4)])
  let swapped = thunks.Plan(offsets: good.offsets, size: good.size, groups: [other], routes: good.routes)
  assert thunks.verify(sections, calls, swapped) is Err(_)
  # Offsets that do not follow from the layout.
  let moved = thunks.Plan(offsets: [0, 16, good.offsets[2]], size: good.size, groups: good.groups, routes: good.routes)
  assert thunks.verify(sections, calls, moved) is Err(_)
  # A route to a group that does not exist.
  let missing = thunks.Plan(offsets: good.offsets, size: good.size, groups: good.groups, routes: [thunks.Via(3, 0)])
  assert thunks.verify(sections, calls, missing) is Err(_)
  let past = thunks.Plan(offsets: good.offsets, size: good.size, groups: good.groups, routes: [thunks.Via(0, 5)])
  assert thunks.verify(sections, calls, past) is Err(_)
  let count = thunks.Plan(offsets: good.offsets, size: good.size, groups: good.groups, routes: [])
  assert thunks.verify(sections, calls, count) is Err(_)
}
