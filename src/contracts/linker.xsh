##! What one linker feature adds to the output. Each feature returns a Part; src/linker/assemble.xsh joins them into one object.

use src.contracts.object

## Sections, symbols and relocations of one feature. All indices are within the Part: InSection(0) is sections[0],
## relocations[i] applies to sections[i], and Relocation.symbol indexes symbols. An Undefined symbol refers to a global by name.
export type Part = {sections: List[object.Section], symbols: List[object.Symbol], relocations: List[List[object.Relocation]]}
