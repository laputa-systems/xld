use src.report.diagnostics

test reason_keeps_only_strerror_text {
  assert diagnostics.reason("/x/y.o: No such file or directory (os error 2)") == "No such file or directory"
  assert diagnostics.reason("/x/y.o: Permission denied") == "Permission denied"
  assert diagnostics.reason("No such file or directory (os error 2)") == "No such file or directory"
}

test prefixes_follow_the_donor_and_color_only_when_asked {
  assert diagnostics.fatal(false, "boom") == "mold: fatal: boom"
  assert diagnostics.error(false, "boom") == "xld: error: boom"
  assert diagnostics.warning(false, "boom") == "xld: warning: boom"
  assert "\x1b[" in diagnostics.fatal(true, "boom")
  assert "\x1b[" in diagnostics.error(true, "boom")
  assert "\x1b[" in diagnostics.warning(true, "boom")
}
