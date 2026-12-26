use src.io.timing

test memory_fields_are_read_from_status_text {
  let text = "Name:\txsh\nVmRSS:\t   23296 kB\nVmHWM:\t   40000 kB\n"
  assert timing.status_kb(text, "VmRSS") == 23296
  assert timing.status_kb(text, "VmHWM") == 40000
  assert timing.status_kb("", "VmRSS") == 0
  assert timing.status_kb("VmRSS: not a number\n", "VmRSS") == 0
}

test cpu_ticks_add_utime_and_stime_after_the_command_name {
  let stat = "123 (xsh) S 1 2 3 4 5 6 7 8 9 10 25 13 0 0 20"
  assert timing.cpu_ticks(stat) == 38
  assert timing.cpu_ticks("no parentheses") == 0
  assert timing.cpu_ticks("1 (a) S 1") == 0
}

test a_null_clock_marks_nothing {
  timing.mark(null, "load")
}
