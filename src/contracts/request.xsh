##! What a caller asks for. The command line and in-process callers build the same Request.

## The output's processor.
export enum Machine { Amd64, Arm64 }

## What the output is. Without `-static`, `-pie`, `-shared` or `-r`, objects alone link as `Static`.
export enum OutputKind { Static, StaticPie, Pie, Shared, Relocatable }

## One input in command-line order. Order decides archive selection and section order.
export enum Input { File(Str) }

## Bounds on untrusted input. Exceeding one is LinkError.Limit.
export type Limits = {
  input_bytes: Int = 4294967296,
  output_bytes: Int = 4294967296,
  sections: Int = 4194304,
  symbols: Int = 67108864,
  relocations: Int = 268435456,
}

const DEFAULT_KIND = Static

## A complete link request. A null machine takes the first object's.
export type Request = {
  machine: Machine? = null,
  inputs: List[Input],
  output: Str = "a.out",
  entry: Str = "_start",
  output_kind: OutputKind = DEFAULT_KIND,
  strip_all: Bool = false,
  limits: Limits,
}
