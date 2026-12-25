# Rejects production code that could borrow another linker or hide an effect. Parses source with xsht, so comments and strings do not count.
# Under src: imports stay in src; no process, network, foreign inspection or dynamic loading; only src/io, src/link.xsh and src/main.xsh touch the host.
# Usage: xsh dev/purity.xsh [-- ROOT]

type Token = {kind: Str, text: Str}

const FORBIDDEN = ["run", "spawn", "process", "applet", "net", "dns", "ssh", "unix", "linux", "module", "sqlite", "elf", "archive"]
const EFFECT_FILES = ["src/link.xsh", "src/main.xsh"]

proc code_of(xsht: Path, file: Path) -> List[Token] {
  let listed = run.text $xsht highlight $file
  var tokens: List[Token] = []
  for line in listed.lines() {
    let token = json.decode(line)?.require(Token)?
    if token.kind not in ["comment", "doc-comment", "string", "path", "regex"] and !token.text.trim().is_empty() { tokens += [token] }
  }
  tokens
}

pure problems_in(name: Str, tokens: List[Token]) -> List[Str] {
  var problems: List[Str] = []
  let effects_allowed = name.starts_with("src/io/") or name in EFFECT_FILES
  let words = tokens |> map { |token| token.text.trim() }
  for index, word in words {
    let previous = if index > 0 { words[index - 1] } else { "" }
    if word == "use" and tokens[index].kind == "keyword" {
      let target = if index + 1 < words.len() { words[index + 1] } else { "" }
      if !target.starts_with("src") { problems += [f"{name}: imports {target}, which is not under src"] }
    }
    if word == "proc" and tokens[index].kind == "keyword" and !effects_allowed { problems += [f"{name}: declares a proc; only src/io, src/link.xsh and src/main.xsh may have effects"] }
    if word in FORBIDDEN and !previous.ends_with(".") and tokens[index].kind != "property" { problems += [f"{name}: uses {word}"] }
    for forbidden in FORBIDDEN {
      if word.starts_with(forbidden + ".") and !previous.ends_with(".") { problems += [f"{name}: uses {word}"] }
    }
  }
  problems
}

let root = path.absolute(if args.len() > 0 { fp"{args[0]}" } else { p"." })?.normalize()
let xsht = path.absolute(p".work/tools/xsht")?
var audited = 0
var problems: List[Str] = []
for entry in fs.walk(root / "src", gitignore: false, hidden: true)? {
  if entry.kind != "file" or !entry.name.ends_with(".xsh") { continue }
  audited += 1
  problems += problems_in(entry.path.normalize().relative_to(root).display(), code_of(xsht, entry.path)?)
}
for problem in problems { eprint f"purity: {problem}" }
if audited == 0 { eprint "purity: no source found" }
exit 1 if !problems.is_empty() or audited == 0
print f"purity: {audited} modules, no foreign linker, process or hidden effect"
