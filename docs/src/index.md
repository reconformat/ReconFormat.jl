```@meta
DocTestSetup = :(using ReconFormat)
```

# ReconFormat.jl

`ReconFormat` reads and writes the recon simulation-results formats, wall and meld, in pure
Julia. The format is specified in recon-spec's
[`SPEC.md`](https://github.com/reconformat/recon-spec/blob/main/SPEC.md) and the normative
[`CLARIFICATIONS.md`](https://github.com/reconformat/recon-spec/blob/main/CLARIFICATIONS.md).

!!! note "Status"
    0.1.0, the first release: the core (msgpack, byte sources, transforms), the readers
    ([Reading files](reading.md)), the writers ([Writing files](writing.md)) and the SciML,
    ModelingToolkit and Dyad converters ([SciML, ModelingToolkit and Dyad](sciml.md)) are done.
    As a 0.x version, the API may still change in a minor release. Install it with
    `Pkg.add("ReconFormat")` (once registered; until then
    `Pkg.add(url = "https://github.com/reconformat/ReconFormat.jl")`).

```@docs
ReconFormat
ReconFormat.version
```

## Byte sources

Readers fetch the byte ranges they need from a source. Offsets are **0-based**, as recon's
own offsets are.

```jldoctest
julia> src = bytesource(UInt8[10, 20, 30, 40]);

julia> read(src, 1, 2)
2-element Vector{UInt8}:
 0x14
 0x1e

julia> read(src, 3, 10)    # short only at the end
1-element Vector{UInt8}:
 0x28
```

```@docs
ByteSource
Base.read(::ByteSource, ::Integer, ::Integer)
sourcesize
readexactly
bytesource
BytesSource
IOSource
URLSource
```

## msgpack

The decoder and encoder are in the submodule `ReconFormat.MsgPack`, not exported. Positions
in byte vectors are 1-based, as Julia's indices are.

```jldoctest
julia> using ReconFormat.MsgPack: encode, decode, unpack_column

julia> bytes = encode(ReconDict("time" => [0.0, 0.5], "n" => 3));

julia> decode(bytes)
ReconDict with 2 entries:
  "time" => Any[0.0, 0.5]
  "n"    => 3

julia> unpack_column(encode([1, 300, -2]))
([1, 300, -2], 7)
```

```@docs
ReconFormat.MsgPack
ReconFormat.MsgPack.unpack
ReconFormat.MsgPack.decode
ReconFormat.MsgPack.unpack_column
ReconFormat.MsgPack.skipvalue
ReconFormat.MsgPack.encode
ReconDict
```

## Transforms

```@docs
Transform
InvTransform
AffTransform
parse_transform
apply_transform
transform_string
```

## Errors

```@docs
ReconError
ReconFormatError
InvalidTransformError
HttpError
SourceChangedError
MissingDataError
UnsupportedCodecError
UnsupportedFilterError
```
