##! Demangling for diagnostics: Itanium C++ and Rust names, as the donor prints them.

use src.demangle.cpp
use src.demangle.rust

## Spells a symbol the way diagnostics show it. Anything that is not a mangled name, or that cannot be read, is returned unchanged.
## A Rust v0 name (_R) and a legacy Rust name (a _ZN path ending in a 17-character hash) read as Rust; any other _Z name reads as C++.
export pure demangle(name: Str) -> Str {
  if name.starts_with("_R") {
    return match rust.demangle_rust(name) {
      Ok(text) => text
      Err(_) => name
    }
  }
  if !name.starts_with("_Z") { return name }
  if rust.is_legacy_rust(name) {
    return match rust.demangle_rust(name) {
      Ok(text) => text
      Err(_) => name
    }
  }
  match cpp.demangle_cpp(name) {
    Ok(text) => text
    Err(_) => name
  }
}

## Spells a name for a diagnostic: Rust when the object says rustc made it or the name uses the v0 scheme, else C++.
export pure display(name: Str, rust: Bool) -> Str {
  if rust or name.starts_with("_R") { demangle_rust(name) } else { demangle_cpp(name) }
}

## Spells a name for a diagnostic unless demangling is off.
export pure shown(name: Str, enabled: Bool, rust: Bool) -> Str {
  if !enabled { return name }
  display(name, rust)
}

## Reads a name as C++ only, as mold does unless the object says rustc made it.
export pure demangle_cpp(name: Str) -> Str {
  match cpp.demangle_cpp(name) {
    Ok(text) => text
    Err(_) => name
  }
}

## Reads a name as Rust only, legacy or v0, keeping trailing characters that are not part of a legacy path.
export pure demangle_rust(name: Str) -> Str {
  match rust.demangle_rust(name) {
    Ok(text) => text
    Err(_) => name
  }
}
