##! The link pipeline and the entry point for in-process callers.

use src.contracts.failure
use src.contracts.object as contract
use src.contracts.plan
use src.contracts.request
use src.elf.object
use src.emit.image
use src.emit.relocatable
use src.io.files
use src.layout.arrange
use src.layout.merge
use src.linker.assemble
use src.resolve.symbols

pure machine_for(wanted: request.Request, objects: List[contract.Object]) -> Result[request.Machine, failure.LinkError] {
  let first = objects[0].machine
  let machine = wanted.machine ?? first
  for unit in objects {
    if unit.machine != machine { return Err(failure.LinkError.Usage(message: f"{unit.name}: incompatible file type: built for another processor")) }
  }
  Ok(machine)
}

pure entry_address(wanted: request.Request, resolution: plan.Resolution, layout: plan.Layout) -> Result[Int, failure.LinkError] {
  match resolution.sites.get(wanted.entry) {
    Ok(site) => arrange.symbol_address(resolution, layout, site)
    Err(_) => Err(failure.LinkError.Undefined(symbol: wanted.entry, input: "", message: f"undefined symbol: {wanted.entry}: the entry point"))
  }
}

## Links in memory and returns the output file's bytes. The same request and input contents give the same bytes.
export proc build(wanted: request.Request) -> Result[Bytes, failure.LinkError] {
  let loaded = files.load(wanted)?
  if loaded.is_empty() { return Err(failure.LinkError.Usage(message: "no input files")) }
  var objects: List[contract.Object] = []
  for input in loaded {
    let parsed = object.parse(input.name, input.data, wanted.limits)?
    # Until the comdat unit lands, a COMDAT group would be kept once per object and link wrongly.
    let comdat = parsed.groups |> any { .comdat }
    if wanted.output_kind != request.Relocatable and comdat { return Err(failure.unsupported(f"{input.name}: COMDAT section groups")) }
    objects += [parsed]
  }
  let machine = machine_for(wanted, objects)?
  if wanted.output_kind == request.Relocatable {
    if wanted.strip_all { return Err(failure.unsupported("-r with --strip-all")) }
    return relocatable.combine(objects, machine, wanted.limits)
  }
  let merged = merge.merge(objects)?
  objects = merged.objects
  let inputs = symbols.resolve(objects)?
  let resolution = symbols.resolve(objects + [assemble.linker_object(objects, inputs.sites, machine, merged.part)])?
  let layout = arrange.arrange(resolution, machine, wanted.limits)?
  image.image(resolution, layout, machine, entry_address(wanted, resolution, layout)?, wanted.strip_all)
}

## Links and publishes the output. On failure the output path is untouched.
export proc link(wanted: request.Request) -> Result[Unit, failure.LinkError] {
  let mode = if wanted.output_kind == request.Relocatable { 0o644 } else { 0o755 }
  files.publish(wanted.output, build(wanted)?, mode)
}
