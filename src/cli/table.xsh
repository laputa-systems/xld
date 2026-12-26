##! The options of the donor's command line, each with how it takes its value and which field it sets.
##!
##! Rows are tried in order and the first match wins, so a short option that takes a joined value (`-L`, `-l`, `-e`) comes
##! after every long option: `-export-dynamic` is `--export-dynamic`, and `-execute-only` is `-e xecute-only`, as in the donor.
##! A row whose key is `ignore` is accepted and dropped. Those are the options the donor itself ignores, and the options
##! that name a plugin, a thread count or colors, none of which can change the output of a link xld performs.

## How an option takes its value.
export enum Form {
  Flag,
  Arg,
  Eq,
  ZFlag,
  ZArg,
  Prefix,
}

## One option: its spelling without dashes (or `-z` value), how it is written, and the key that names its action.
export type Spec = {form: Form, name: Str, key: Str}

pure flag(name: Str) -> Spec {
  Spec(form: Flag, name: name, key: name)
}

pure flag_as(name: Str, key: Str) -> Spec {
  Spec(form: Flag, name: name, key: key)
}

pure arg(name: Str) -> Spec {
  Spec(form: Arg, name: name, key: name)
}

pure arg_as(name: Str, key: Str) -> Spec {
  Spec(form: Arg, name: name, key: key)
}

pure eq(name: Str) -> Spec {
  Spec(form: Eq, name: name, key: f"{name}=")
}

pure z(name: Str) -> Spec {
  Spec(form: ZFlag, name: name, key: f"z-{name}")
}

pure z_as(name: Str, key: Str) -> Spec {
  Spec(form: ZFlag, name: name, key: key)
}

pure za(name: Str) -> Spec {
  Spec(form: ZArg, name: name, key: f"z-{name}")
}

pure dropped_flag(name: Str) -> Spec {
  Spec(form: Flag, name: name, key: "ignore")
}

pure dropped_arg(name: Str) -> Spec {
  Spec(form: Arg, name: name, key: "ignore")
}

pure dropped_z(name: Str) -> Spec {
  Spec(form: ZFlag, name: name, key: "ignore")
}

# The names that the donor, or this table, ignores.
const IGNORED_FLAGS = [
  "EB", "EL", "O0", "O1", "O2", "verbose", "nostdlib", "no-add-needed", "no-call-graph-profile-sort",
  "no-copy-dt-needed-entries", "sort-common", "dc", "dp", "fix-cortex-a53-835769", "fix-cortex-a53-843419",
  "nodefaultlibs", "warn-constructors", "warn-execstack", "warn-execstack-objects", "no-warn-execstack",
  "error-execstack", "no-error-execstack", "long-plt", "secure-plt", "no-keep-memory", "warn-once",
  "detach", "no-detach", "fork", "no-fork", "quick-exit", "no-quick-exit", "perf", "stats",
  "threads", "no-threads", "mmap-output-file", "no-mmap-output-file", "be8", "be32",
  "fat-lto-objects", "no-fat-lto-objects", ":lto-pass2", "lto-cs-profile-generate", "lto-debug-pass-manager",
  "disable-verify", "lto-emit-asm", "no-legacy-pass-manager", "no-lto-legacy-pass-manager",
  "opt-remarks-with-hotness", "lto-pseudo-probe-for-profiling", "save-temps", "thinlto-emit-imports-files",
  "thinlto-index-only",
]

const IGNORED_ARGS = [
  "sort-section", "rpath-link", "max-cache-size", "fuse-ld", "mllvm", "plugin", "plugin-opt", "thread-count",
  ":ignore-ir-file", "lto-cs-profile-file", "lto-partitions", "lto-obj-path", "opt-remarks-filename",
  "opt-remarks-format", "opt-remarks-hotness-threshold", "opt-remarks-passes", "lto-sample-profile",
  "thinlto-index-only", "thinlto-object-suffix-replace", "thinlto-prefix-replace", "thinlto-cache-dir",
  "thinlto-cache-policy", "thinlto-jobs",
]

## Every option, long forms first and the short options that take a joined value last.
export pure table() -> List[Spec] {
  var rows = [
    flag("help"), flag("version"), flag_as("v", "show-version"), flag_as("V", "show-version-details"),
    flag_as("color-diagnostics", "color-auto"), flag_as("color-diagnostics=auto", "color-auto"),
    flag_as("color-diagnostics=always", "color-always"), flag_as("color-diagnostics=never", "color-never"),
    flag_as("no-color-diagnostics", "color-never"),
    flag("end-lib"), flag("start-lib"), flag("export-dynamic"), flag_as("E", "export-dynamic"),
    flag("no-export-dynamic"), flag("Bsymbolic"), flag("Bsymbolic-functions"), flag("Bsymbolic-non-weak"),
    flag("Bsymbolic-non-weak-functions"), flag("Bno-symbolic"), arg("exclude-libs"),
    flag_as("q", "emit-relocs"), flag("emit-relocs"), arg("Map"), flag("print-dependencies"),
    flag("print-map"), flag_as("M", "print-map"), flag("Bstatic"), flag_as("dn", "Bstatic"),
    flag_as("static", "Bstatic"), flag("Bdynamic"), flag_as("dy", "Bdynamic"), flag("shared"),
    flag_as("Bshareable", "shared"), arg("spare-dynamic-tags"), arg("spare-program-headers"),
    flag("start-stop"), arg("dependency-file"), arg("defsym"), flag("default-symver"),
    flag("noinhibit-exec"), flag("shuffle-sections"), eq("shuffle-sections"), flag("reverse-sections"),
    flag("rosegment"), flag("no-rosegment"), arg("trace-symbol"), arg("filler"),
    arg("library-path"), arg("sysroot"), arg("unique"), arg("unresolved-symbols"), arg("--undefined-glob"),
    arg("require-defined"), arg("init"), arg("fini"), arg("hash-style"), arg("soname"), arg("audit"),
    arg("depaudit"), flag("allow-multiple-definition"), flag("apply-dynamic-relocs"),
    flag("no-apply-dynamic-relocs"), flag("trace"), flag_as("t", "trace"), flag("eh-frame-hdr"),
    flag("no-eh-frame-hdr"), flag("pie"), flag_as("pic-executable", "pie"), flag("no-pie"),
    flag_as("no-pic-executable", "no-pie"), flag_as("nopie", "no-pie"), flag("relax"), flag("no-relax"),
    flag("gdb-index"), flag("no-gdb-index"), flag("relocatable"), flag_as("r", "relocatable"),
    flag_as("i", "relocatable"), flag("relocatable-merge-sections"), flag("pack-dyn-relocs=relr"),
    z_as("pack-relative-relocs", "pack-dyn-relocs=relr"), flag("pack-dyn-relocs=android"),
    flag("pack-dyn-relocs=android+relr"), flag("pack-dyn-relocs=none"),
    z_as("nopack-relative-relocs", "pack-dyn-relocs=none"), flag("--use-android-relr-tags"),
    flag("no-use-android-relr-tags"), eq("package-metadata"), arg("directory"), arg("chroot"),
    flag("warn-common"), flag("no-warn-common"), flag("warn-rwx-segments"), flag("no-warn-rwx-segments"),
    flag("error-rwx-segments"), flag("no-error-rwx-segments"), flag("warn-shared-textrel"),
    flag("warn-textrel"), flag("enable-new-dtags"), flag("disable-new-dtags"), flag("--execute-only"),
    flag("zero-to-bss"), flag("compact-debug"), arg("compress-debug-sections"), arg("wrap"),
    flag("--omagic"), flag_as("N", "--omagic"), flag("--no-omagic"), arg("--oformat"),
    arg("retain-symbols-file"), arg("section-align"), arg("section-start"), arg("section-order"),
    arg("Tbss"), arg("Tdata"), arg("Ttext"), arg("Ttext-segment"), flag("repro"),
    z("now"), z("lazy"), z("cet-report=none"), z("cet-report=warning"), z("cet-report=error"),
    z("bti-report=none"), z("bti-report=warning"), z("bti-report=error"), z("gcs-report=none"),
    z("gcs-report=warning"), z("gcs-report=error"), z("gcs-report-dynamic=none"),
    z("gcs-report-dynamic=warning"), z("gcs-report-dynamic=error"), z("execstack"),
    z("execstack-if-needed"), za("max-page-size"), z("start-stop-visibility=protected"),
    z("start-stop-visibility=hidden"), z("noexecstack"), z("relro"), z("norelro"), z("defs"),
    flag_as("no-undefined", "z-defs"), z("undefs"), z("nodlopen"), z("nodelete"), z("nocopyreloc"),
    z("nodump"), z("global"), z("initfirst"), z("interpose"), z("ibt"), dropped_z("ibtplt"),
    z("force-bti"), z("pac-plt"), z("gcs=implicit"), z("gcs=never"), z("gcs=always"),
    z_as("muldefs", "allow-multiple-definition"), z("keep-text-section-prefix"),
    z("nokeep-text-section-prefix"), z("shstk"), z("text"), z("notext"), z("textoff"), z("origin"),
    z("nodefaultlib"), eq("separate-debug-file"), flag("separate-debug-file"),
    flag("no-separate-debug-file"), z("separate-loadable-segments"), z("separate-code"),
    z("noseparate-code"), za("stack-size"), z("dynamic-undefined-weak"), z("nodynamic-undefined-weak"),
    z("sectionheader"), z("nosectionheader"), z("rodynamic"), z("x86-64-v2"), z("x86-64-v3"),
    z("x86-64-v4"), z("rewrite-endbr"), z("norewrite-endbr"), flag("nmagic"), flag("no-nmagic"),
    flag_as("n", "nmagic"), flag("fatal-warnings"), flag("no-fatal-warnings"), flag_as("w", "no-warnings"),
    flag("no-warnings"), flag("demangle"), flag("no-demangle"), flag("gc-sections"), flag("no-gc-sections"), flag("gc-keep-exported"), flag("no-gc-keep-exported"), flag("print-gc-sections"),
    eq("print-gc-sections"), flag("no-print-gc-sections"), arg("discard-section"),
    arg("no-discard-section"), arg("icf"), flag("no-icf"), flag("ignore-data-address-equality"),
    arg("image-base"), arg("physical-image-base"), flag("print-icf-sections"), eq("print-icf-sections"),
    flag("no-print-icf-sections"), Spec(form: Eq, name: "threads", key: "ignore"), flag("discard-all"), flag_as("x", "discard-all"),
    flag("discard-locals"), flag_as("X", "discard-locals"), flag("discard-none"), flag("strip-all"), flag_as("s", "strip-all"),
    flag("strip-debug"), flag_as("S", "strip-debug"), flag("warn-unresolved-symbols"),
    flag("error-unresolved-symbols"), arg("rpath"), flag("--undefined-version"),
    flag("no-undefined-version"), arg_as("undefined", "undefined"), flag("build-id"), arg_as("build-id", "build-id="),
    flag("no-build-id"), arg("--format"), flag("allow-shlib-undefined"), flag("no-allow-shlib-undefined"),
    arg("filter"), arg("auxiliary"), arg("version-script"), arg("dynamic-list"),
    flag("dynamic-list-data"), arg("--export-dynamic-symbol"), arg("--export-dynamic-symbol-list"),
    arg("entry"), flag("as-needed"), flag("no-as-needed"), flag("whole-archive"),
    flag("no-whole-archive"), arg("--library"), arg("script"), flag("push-state"), flag("pop-state"),
    flag("start-group"), flag("end-group"), flag("("), flag(")"), arg("--output"), arg("dynamic-linker"),
    flag("no-dynamic-linker"),
    Spec(form: Prefix, name: "--lto-O", key: "ignore"),
    dropped_z("combreloc"), dropped_z("nocombreloc"), Spec(form: ZArg, name: "common-page-size", key: "ignore"),
  ]
  for name in IGNORED_FLAGS { rows += [dropped_flag(name)] }
  for name in IGNORED_ARGS { rows += [dropped_arg(name)] }
  rows += [
    arg_as("o", "--output"), arg_as("I", "dynamic-linker"), arg_as("y", "trace-symbol"),
    arg_as("L", "library-path"), arg_as("C", "directory"), arg_as("h", "soname"), arg_as("P", "depaudit"),
    arg("R"), arg_as("u", "undefined"), dropped_arg("O"), arg("m"), arg_as("F", "filter"),
    arg_as("f", "auxiliary"), arg_as("e", "entry"), arg_as("l", "--library"), arg_as("T", "script"), arg_as("b", "--format"),
  ]
  rows
}
