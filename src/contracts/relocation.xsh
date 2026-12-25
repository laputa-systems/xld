##! The interface each processor's relocation module implements: width(kind) and encode(kind, before, operands).

## Operands in ABI notation: symbol is S, addend is A, place is P. All are 64-bit words.
export type Operands = {symbol: Int, addend: Int, place: Int}

## Why a value does not fit its field.
export error EncodeError = OutOfRange(message: Str) | Misaligned(message: Str)
