##! The interface each processor's relocation module implements: width(kind) and encode(kind, before, operands).

## Operands in ABI notation: symbol is S, addend is A, place is P. All are 64-bit words. weak_undefined marks S as
## an unresolved weak undefined symbol, which an executable resolves to zero.
export type Operands = {symbol: Int, addend: Int, place: Int, weak_undefined: Bool = false}

## Why a value does not fit its field.
export error EncodeError = OutOfRange(message: Str) | Misaligned(message: Str)

## What the operand S of a relocation stands for. Address is the symbol's address, Slot is the address of the symbol's
## global offset table slot, and SlotOffset that address minus the table's. GotBase is the table's address, whatever
## the symbol. GotOffset is the symbol's address minus the table's. SymbolSize is the symbol's size. TpOffset is the symbol's address minus the thread pointer that the output's PT_TLS segment implies,
## and DtpOffset its address minus the start of that segment. TpSlot is the address of the symbol's thread-pointer slot,
## which holds the TpOffset the way a Slot holds an address. Descriptor is the address of the symbol's two-word TLS
## descriptor in the table, ModuleSlot the address of its two-word local-dynamic block, and TlsGd the address of the
## symbol's two-word general-dynamic block: module identifier, then its offset from the start of that block.
export enum Reference { Address, Slot, SlotOffset, GotBase, GotOffset, SymbolSize, TpOffset, DtpOffset, TpSlot, Descriptor, ModuleSlot, TlsGd }
