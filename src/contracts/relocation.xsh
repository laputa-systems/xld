##! The interface each processor's relocation module implements: width(kind) and encode(kind, before, operands).

## Operands in ABI notation: symbol is S, addend is A, place is P. All are 64-bit words.
export type Operands = {symbol: Int, addend: Int, place: Int}

## Why a value does not fit its field.
export error EncodeError = OutOfRange(message: Str) | Misaligned(message: Str)

## What the operand S of a relocation stands for. Address is the symbol's address. Slot is the address of the symbol's
## global offset table slot. GotBase is the table's address, whatever the symbol. GotOffset is the symbol's address
## minus the table's.
export enum Reference { Address, Slot, GotBase, GotOffset }
