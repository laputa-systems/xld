##! Plans range extension thunks for arm64 branches. A BL or B reaches 128 MiB each way; a call that cannot
##! reach its target goes to an entry in a thunk group (adrp x16; add x16, x16, lo; br x16) that it can reach.
##!
##! The planner takes section sizes and alignments in output order and the calls between them, and returns the
##! address of every section, the groups with their entries, and the route of every call. It does not look at
##! contents. The donor's scheme (elf/thunks.rs) is followed: sections are batched by 32 MiB, a group follows
##! each batch, and a first pass gives every call to another section an entry. A second pass drops entries that no
##! call needs and moves the sections. Dropping an entry can lengthen a distance when a section's alignment absorbs
##! the shift, so the second pass re-adds an entry for any call it finds out of range and starts again; the loop
##! only adds entries, so it ends. `verify` then checks every call against the final addresses on its own.

use src.contracts.failure

## A call reaches this many bytes forward, and this many back.
export const REACH = 134217728
## Sections are batched by this many bytes; a thunk group follows each batch.
export const BATCH = 33554432
## A single thunk group stays under this many bytes.
export const MAX_GROUP = 16777216
## An entry is three instructions, 12 bytes.
export const ENTRY_SIZE = 12
## Entries and groups start at multiples of this, so an entry takes this many bytes of the group.
export const ENTRY_ALIGN = 16
# adrp reaches 4 GiB from the page of the entry; keep two pages of margin as the donor does.
const ADRP_REACH = 4294959104
const LIMIT = 1099511627776

## An input section in output order. Align is a power of two.
export type Section = {size: Int, align: Int}

## A branch at section + offset to target_section + target_offset.
export type Call = {section: Int, offset: Int, target_section: Int, target_offset: Int}

## A thunk entry's destination.
export type Target = {section: Int, offset: Int}

## A thunk group placed after the first `before` sections. Its entries sit at offset + n * ENTRY_ALIGN.
export type Group = {before: Int, offset: Int, targets: List[Target]}

## How a call gets to its target: directly, or through entry `entry` of group `group`.
export enum Route { Direct, Via(Int, Int) }

## offsets are the section offsets from the start of the output section, size its total size.
export type Plan = {offsets: List[Int], size: Int, groups: List[Group], routes: List[Route]}

type Slot = {group: Int, entry: Int}
type Placed = {offsets: List[Int], group_offsets: List[Int], size: Int}

pure align_up(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

pure key_of(section: Int, offset: Int) -> Str {
  f"{section} {offset}"
}

pure bad(problem: Str) -> failure.LinkError {
  failure.malformed("thunk plan", problem)
}

pure in_reach(distance: Int) -> Bool {
  distance >= 0 - REACH and distance < REACH
}

pure check_input(sections: List[Section], calls: List[Call]) -> Result[Unit, failure.LinkError] {
  for index, section in sections {
    if section.size < 0 or section.size > LIMIT { return Err(bad(f"section {index} has size {section.size}")) }
    if section.align < 1 or section.align > LIMIT or section.align.word_and(section.align - 1) != 0 { return Err(bad(f"section {index} has alignment {section.align}")) }
  }
  for index, call in calls {
    if call.section < 0 or call.section >= sections.len() { return Err(bad(f"call {index} is in section {call.section}, which does not exist")) }
    if call.target_section < 0 or call.target_section >= sections.len() { return Err(bad(f"call {index} targets section {call.target_section}, which does not exist")) }
    if call.offset < 0 or call.offset + 4 > sections[call.section].size { return Err(bad(f"call {index} at offset {call.offset} lies outside section {call.section}")) }
    if call.target_offset < 0 or call.target_offset > sections[call.target_section].size { return Err(bad(f"call {index} targets offset {call.target_offset} outside section {call.target_section}")) }
  }
  Ok(())
}

## Lays out sections and groups. `before[g]` and `counts[g]` describe group g; groups with the same `before` keep their order.
export pure place(sections: List[Section], before: List[Int], counts: List[Int]) -> Placed {
  var offsets: List[Int] = []
  var group_offsets: List[Int] = []
  var next_group = 0
  var offset = 0
  for index, section in sections {
    while next_group < before.len() and before[next_group] <= index {
      offset = if counts[next_group] > 0 { align_up(offset, ENTRY_ALIGN) } else { offset }
      group_offsets += [offset]
      offset += counts[next_group] * ENTRY_ALIGN
      next_group += 1
    }
    offset = align_up(offset, section.align)
    offsets += [offset]
    offset += section.size
  }
  while next_group < before.len() {
    offset = if counts[next_group] > 0 { align_up(offset, ENTRY_ALIGN) } else { offset }
    group_offsets += [offset]
    offset += counts[next_group] * ENTRY_ALIGN
    next_group += 1
  }
  Placed(offsets: offsets, group_offsets: group_offsets, size: offset)
}

# First index in [low, high) whose section ends at or after `limit`; section ends do not decrease.
pure first_end_at_or_after(offsets: List[Int], sections: List[Section], low: Int, high: Int, limit: Int) -> Int {
  var lo = low
  var hi = high
  while lo < hi {
    let mid = (lo + hi) / 2
    if offsets[mid] + sections[mid].size < limit { lo = mid + 1 } else { hi = mid }
  }
  lo
}

# First index in [low, high) whose offset is at or after `limit`.
pure first_offset_at_or_after(offsets: List[Int], low: Int, high: Int, limit: Int) -> Int {
  var lo = low
  var hi = high
  while lo < hi {
    let mid = (lo + hi) / 2
    if offsets[mid] < limit { lo = mid + 1 } else { hi = mid }
  }
  lo
}

# What the first pass decides: where each group goes and what it holds, assuming every call to another section needs an entry.
type Rough = {before: List[Int], targets: List[List[Target]]}

pure targets_sorted(targets: List[Target]) -> List[Target] {
  targets |> sort-by .offset |> sort-by .section
}

pure first_pass(sections: List[Section], calls: List[Call]) -> Result[Rough, failure.LinkError] {
  let n = sections.len()
  var by_section: List[List[Int]] = []
  for _ in range(n) { by_section += [[]] }
  for index, call in calls { by_section[call.section] += [index] }

  var offsets: List[Int] = []
  for _ in range(n) { offsets += [0 - 1] }
  var before: List[Int] = []
  var targets: List[List[Target]] = []
  var group_starts: List[Int] = []
  var marked: Map[Bool] = {}
  var oldest = 0
  var a = 0
  var b = 0
  var d = 0
  var offset = 0
  while b < n {
    while d < n {
      let section = sections[d]
      if b != d {
        let thunk_end = align_up(align_up(offset, section.align) + section.size, ENTRY_ALIGN) + MAX_GROUP
        if thunk_end > offsets[b] + REACH { break }
      }
      offset = align_up(offset, section.align)
      offsets[d] = offset
      offset += section.size
      d += 1
    }
    # The batch is b..c, at most 32 MiB; it ends before the first section that reaches past the limit.
    let c = first_end_at_or_after(offsets, sections, b + 1, d, offsets[b] + BATCH)
    let c_offset = if c == d { offset } else { offsets[c] }
    a = first_offset_at_or_after(offsets, a, b, c_offset - REACH)
    # A group that the batch cannot reach no longer serves its targets.
    while oldest < targets.len() and group_starts[oldest] < offsets[a] {
      for target in targets[oldest] { marked[key_of(target.section, target.offset)] = false }
      oldest += 1
    }
    var wanted: List[Target] = []
    for section in range(b, c) {
      for index in by_section[section] {
        let call = calls[index]
        if call.target_section == section { continue }
        let key = key_of(call.target_section, call.target_offset)
        if marked.get(key) ?? false { continue }
        marked[key] = true
        wanted += [Target(section: call.target_section, offset: call.target_offset)]
      }
    }
    if !wanted.is_empty() {
      offset = align_up(offset, ENTRY_ALIGN)
      let size = wanted.len() * ENTRY_ALIGN
      if size >= MAX_GROUP { return Err(failure.LinkError.Limit(limit: "thunk group", message: f"a thunk group of {wanted.len()} entries does not fit in {MAX_GROUP} bytes")) }
      before += [d]
      targets += [targets_sorted(wanted)]
      group_starts += [offset]
      offset += size
    }
    b = c
  }
  Ok(Rough(before: before, targets: targets))
}

# Distance from a call to its target, with no thunk.
pure direct_distance(offsets: List[Int], call: Call) -> Int {
  offsets[call.target_section] + call.target_offset - offsets[call.section] - call.offset
}

pure entry_distance(placed: Placed, group: Int, rank: Int, offsets: List[Int], call: Call) -> Int {
  placed.group_offsets[group] + rank * ENTRY_ALIGN - offsets[call.section] - call.offset
}

# Picks the entry slot nearest to the call by distance, among slots in reach. Returns its index in `slots`, or -1.
pure nearest(slots: List[Slot], ranks: List[List[Int]], placed: Placed, offsets: List[Int], call: Call, want_kept: Bool, kept: List[List[Bool]]) -> Int {
  var best = 0 - 1
  var best_distance = 0
  for index, slot in slots {
    if kept[slot.group][slot.entry] != want_kept { continue }
    let distance = entry_distance(placed, slot.group, ranks[slot.group][slot.entry], offsets, call)
    if !in_reach(distance) { continue }
    let length = if distance < 0 { 0 - distance } else { distance }
    if best < 0 or length < best_distance {
      best = index
      best_distance = length
    }
  }
  best
}

pure rank_table(kept: List[List[Bool]]) -> List[List[Int]] {
  var table: List[List[Int]] = []
  for flags in kept {
    var row: List[Int] = []
    var count = 0
    for flag in flags {
      row += [count]
      if flag { count += 1 }
    }
    table += [row]
  }
  table
}

pure kept_counts(kept: List[List[Bool]]) -> List[Int] {
  var counts: List[Int] = []
  for flags in kept {
    var count = 0
    for flag in flags {
      if flag { count += 1 }
    }
    counts += [count]
  }
  counts
}

pure overflow(index: Int, call: Call, message: Str) -> failure.LinkError {
  failure.LinkError.Overflow(input: "thunk plan", section: f"section {call.section}", offset: call.offset, message: f"call {index} from section {call.section}+{call.offset} to section {call.target_section}+{call.target_offset}: {message}")
}

## Plans the thunks. Fails when a call cannot be given a route, with the call named.
export pure plan(sections: List[Section], calls: List[Call]) -> Result[Plan, failure.LinkError] {
  check_input(sections, calls)?
  let rough = first_pass(sections, calls)?

  var slots_of: Map[List[Slot]] = {}
  var kept: List[List[Bool]] = []
  for group, group_targets in rough.targets {
    var flags: List[Bool] = []
    for entry, target in group_targets {
      let key = key_of(target.section, target.offset)
      slots_of[key] = (slots_of.get(key) ?? []) + [Slot(group: group, entry: entry)]
      flags += [false]
    }
    kept += [flags]
  }

  var placed = place(sections, rough.before, kept_counts(kept))
  var ranks = rank_table(kept)
  var routes: List[Route] = []
  var changed = true
  while changed {
    changed = false
    routes = []
    for index, call in calls {
      if in_reach(direct_distance(placed.offsets, call)) {
        routes += [Direct]
        continue
      }
      if call.target_section == call.section { return Err(overflow(index, call, "the target is within the section but out of reach")) }
      let slots = slots_of.get(key_of(call.target_section, call.target_offset)) ?? []
      var chosen = nearest(slots, ranks, placed, placed.offsets, call, true, kept)
      if chosen < 0 {
        chosen = nearest(slots, ranks, placed, placed.offsets, call, false, kept)
        if chosen < 0 { return Err(overflow(index, call, "no thunk entry for the target is in reach")) }
        kept[slots[chosen].group][slots[chosen].entry] = true
        changed = true
      }
      routes += [Via(slots[chosen].group, slots[chosen].entry)]
    }
    if changed {
      placed = place(sections, rough.before, kept_counts(kept))
      ranks = rank_table(kept)
    }
  }

  # Only kept entries are real; groups with none disappear and the rest are renumbered.
  var groups: List[Group] = []
  var new_group: List[Int] = []
  for group, group_targets in rough.targets {
    var real: List[Target] = []
    for entry, target in group_targets {
      if kept[group][entry] { real += [target] }
    }
    if real.is_empty() {
      new_group += [0 - 1]
    } else {
      new_group += [groups.len()]
      groups += [Group(before: rough.before[group], offset: placed.group_offsets[group], targets: real)]
    }
  }
  var final_routes: List[Route] = []
  for route in routes {
    match route {
      Direct => final_routes += [Direct]
      Via(group, entry) => final_routes += [Via(new_group[group], ranks[group][entry])]
    }
  }
  let result = Plan(offsets: placed.offsets, size: placed.size, groups: groups, routes: final_routes)
  verify(sections, calls, result)?
  Ok(result)
}

## Checks a plan from its own contents: the layout follows from the sections and groups, every call reaches its
## destination, and every entry reaches its target. Used on every plan, and by tests on hand-made ones.
export pure verify(sections: List[Section], calls: List[Call], plan: Plan) -> Result[Unit, failure.LinkError] {
  check_input(sections, calls)?
  if plan.routes.len() != calls.len() { return Err(bad(f"{plan.routes.len()} routes for {calls.len()} calls")) }
  var before: List[Int] = []
  var counts: List[Int] = []
  var last = 0
  for group in plan.groups {
    if group.before < last or group.before > sections.len() { return Err(bad(f"a group is placed after section {group.before}, out of order")) }
    last = group.before
    before += [group.before]
    counts += [group.targets.len()]
  }
  let placed = place(sections, before, counts)
  if placed.offsets != plan.offsets or placed.size != plan.size { return Err(bad("the offsets do not follow from the sections and groups")) }
  for index, group in plan.groups {
    if group.offset != placed.group_offsets[index] { return Err(bad(f"group {index} is not where the layout puts it")) }
    for entry, target in group.targets {
      if target.section < 0 or target.section >= sections.len() or target.offset < 0 or target.offset > sections[target.section].size { return Err(bad(f"group {index} entry {entry} has a target outside the sections")) }
      let at = group.offset + entry * ENTRY_ALIGN
      let distance = plan.offsets[target.section] + target.offset - at
      if distance >= ADRP_REACH or distance <= 0 - ADRP_REACH { return Err(failure.unsupported(f"thunk entry {entry} of group {index} is {distance} bytes from its target, beyond adrp reach")) }
    }
  }
  for index, call in calls {
    let from = plan.offsets[call.section] + call.offset
    match plan.routes[index] {
      Direct => {
        if !in_reach(direct_distance(plan.offsets, call)) { return Err(overflow(index, call, "out of reach without a thunk")) }
      }
      Via(group, entry) => {
        if group < 0 or group >= plan.groups.len() { return Err(bad(f"call {index} uses group {group}, which does not exist")) }
        let chosen = plan.groups[group]
        if entry < 0 or entry >= chosen.targets.len() { return Err(bad(f"call {index} uses entry {entry} of group {group}, which does not exist")) }
        let target = chosen.targets[entry]
        if target.section != call.target_section or target.offset != call.target_offset { return Err(bad(f"call {index} uses an entry for another target")) }
        if !in_reach(chosen.offset + entry * ENTRY_ALIGN - from) { return Err(overflow(index, call, "the thunk entry is out of reach")) }
      }
    }
  }
  Ok(())
}
