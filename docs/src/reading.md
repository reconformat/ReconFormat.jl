# Reading files

```@meta
CurrentModule = ReconFormat
```

[`openmeld`](@ref) and [`openwall`](@ref) open the two formats; [`openrecon`](@ref) opens
either, chosen by the file's identifier. Each takes a path, a URL, bytes, a seekable `IO` or a
[`ByteSource`](@ref), and has a do-block form that closes the file afterwards.

```julia
using ReconFormat, DataFrames

openrecon("results.mld") do r
    tablenames(r)                     # ["T"]
    t = table(r, "T")
    t.variables                       # every signal and alias, in the writer's order
    readcolumn(t, "x")                # a typed vector, transform applied
    t["x"]                            # the same
    readcolumns(t, ["time", "x"])     # neighbouring blocks in one read
    DataFrame(t)                      # every table is a Tables.jl source
    fields(object(r, "params"))       # an object's fields
end
```

A meld is read lazily: opening reads the header (one `Range` request over HTTP when it fits in
the first 64 KiB), and each column's block is read, decompressed and decoded when first asked
for, then kept untransformed in a byte-bounded least-recently-used cache, so an alias costs
nothing once its signal has been read. A wall is read in one pass when opened; a file still
being written can be followed with [`refresh!`](@ref).

Compressed melds (CLARIFICATIONS 7) are read when `comp` is `"gzip"` (CodecZlib.jl) or `true`
(bzip2, CodecBzip2.jl), including the `"shuffle"` filter on float columns. Any other `comp`
leaves the header readable but refuses the data with [`UnsupportedCodecError`](@ref); an
unknown filter refuses that variable with [`UnsupportedFilterError`](@ref). A variable whose
offsets were never written (an interrupted writer, 6.4) throws [`MissingDataError`](@ref),
and [`isavailable`](@ref) says so beforehand.

## Opening

```@docs
openrecon
openmeld
openwall
```

## Files, tables and objects

```@docs
ReconFile
tablenames
objectnames
table
object
tableof
ReconTable
hasvariable
variablemetadata
transformof
isavailable
readcolumn
readcolumns
rowcount
ReconObject
fields
ReconColumns
```

## Melds

```@docs
MeldReader
MeldTable
MeldObject
clearcache!
ReconFormat.unshuffle
```

## Walls

```@docs
Wall
WallTable
WallObject
aliasof
istruncated
iscorrupt
refresh!
```

## Canonical JSON and `recon-dump`

The canonical form is what recon-spec's conformance fixtures hold and every implementation
prints. `bin/recon-dump.jl` prints it for a file or URL, for recon-spec's `tools/check.py`:

```
julia --project=path/to/ReconFormat.jl path/to/ReconFormat.jl/bin/recon-dump.jl FILE|URL
python tools/check.py julia --project=... .../bin/recon-dump.jl     # from recon-spec
```

```@docs
canonical
dumpcanonical
```
