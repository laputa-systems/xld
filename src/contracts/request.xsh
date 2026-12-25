##! What a caller asks for. The command line and in-process callers build the same Request.

## The output's processor.
export enum Machine { Amd64, Arm64 }

## One input in command-line order. Order decides archive selection and section order.
export enum Input { File(Str) }

## The note of a build id: none, a digest of the output, random bytes or fixed bytes.
export enum BuildId { NoId, Md5, Sha1, Sha256, Uuid, Hex(Bytes) }

const DEFAULT_BUILD_ID = NoId

## Bounds on untrusted input. Exceeding one is LinkError.Limit.
export type Limits = {
  input_bytes: Int = 4294967296,
  output_bytes: Int = 4294967296,
  sections: Int = 4194304,
  symbols: Int = 67108864,
  relocations: Int = 268435456,
}

## A complete link request for a static, non-relocatable executable. A null machine takes the first object's.
export type Request = {
  machine: Machine? = null,
  inputs: List[Input],
  output: Str = "a.out",
  entry: Str = "_start",
  strip_all: Bool = false,
  build_id: BuildId = DEFAULT_BUILD_ID,
  limits: Limits,
}
