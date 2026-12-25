##! Chooses the definition of every global name.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan

## Resolves names across objects in input order. A strong definition beats a weak one; two strong ones are an error.
## Common symbols define nothing here: the linker's object defines the ones no input does. imports names the globals
## a shared library defines, which satisfy a reference without a definition in the objects.
export pure resolve(objects: List[object.Object], imports: Map[Bool] = {}) -> Result[plan.Resolution, failure.LinkError] {
  var sites: Map[plan.Site] = {}
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined or symbol.place is object.Common { continue }
      let known = sites.get(symbol.name)
      if let Ok(site) = known {
        let earlier = objects[site.object].symbols[site.symbol]
        if symbol.bind == abi.STB_WEAK { continue }
        if earlier.bind != abi.STB_WEAK {
          let first = objects[site.object].name
          return Err(failure.LinkError.Duplicate(symbol: symbol.name, first: first, second: unit.name, message: f"duplicate symbol: {symbol.name}: defined in {first} and {unit.name}"))
        }
      }
      sites[symbol.name] = plan.Site(object: object_index, symbol: index)
    }
  }
  Ok(plan.Resolution(objects: objects, sites: sites, imports: imports))
}

## The definition that symbol index of an object refers to, or null for a weak reference nothing defines or a name a
## shared library supplies.
export pure definition(resolution: plan.Resolution, object_index: Int, index: Int) -> Result[plan.Site?, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let symbol = unit.symbols[index]
  if index < unit.first_global { return Ok(plan.Site(object: object_index, symbol: index)) }
  if let Ok(site) = resolution.sites.get(symbol.name) { return Ok(site) }
  if symbol.bind == abi.STB_WEAK { return Ok(null) }
  if symbol.name in resolution.imports { return Ok(null) }
  Err(failure.LinkError.Undefined(symbol: symbol.name, input: unit.name, message: f"undefined symbol: {symbol.name}: referenced by {unit.name}"))
}
