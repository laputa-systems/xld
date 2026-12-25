# Architecture

```
arguments -> Request -> load -> parse -> resolve -> linker's object -> arrange -> relocate and write
src/cli      contracts   src/io  src/elf  src/resolve  src/linker      src/layout  src/reloc, src/emit
```

`src/link.xsh` is the only place that knows the order. Every stage is a pure function from the contracts of one to the next. The command line and in-process callers build the same `Request`, and the output is published only when the whole link succeeded.

## Contracts

`src/contracts/` holds the types that stages share. Adding a field with a default is fine in any unit that shares the directory; changing the meaning of a field needs the coordinator.

- `object.Object`: a validated input. Later stages do not check indices again.
- `plan.Resolution`: all objects, and the definition of each global name.
- `plan.Layout`: chunks (output sections), segments, and the address of each input section.
- `failure.LinkError`: every way a link fails. Each has a message as the donor words it.

## Two conventions that keep the stages simple

**Passes rewrite objects.** Group deduplication, garbage collection and merging take objects and return objects. A discarded section has kind SHT_NULL, size 0, no data and no relocations. Contents that move keep their symbols valid through `Place.InObject`.

**The linker is an input.** What the linker adds (common storage, the GOT, PLT, dynamic tables, notes, boundary symbols) is a section or symbol of one more object, named `<linker>`. Each feature is a file in `src/linker/` returning a `linker.Part`, listed in `src/linker/assemble.xsh`. Contents that are addresses are written as relocations, so the normal relocation pass fills them. Only tables that need sorting by final address, or a digest of the output, are computed after layout.

## Processors

`src/reloc/amd64.xsh` and `arm64.xsh` have the same interface: `width(kind)` and `encode(kind, before, operands)`. They do arithmetic only, and are checked against field bytes recorded from the donor in `conformance/vectors/`. What S means for a relocation (the symbol, its GOT slot, its thread offset) is decided before `encode`.
