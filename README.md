# ReconFormat.jl

[![CI](https://github.com/reconformat/ReconFormat.jl/actions/workflows/CI.yml/badge.svg)](https://github.com/reconformat/ReconFormat.jl/actions/workflows/CI.yml)
[![Docs: stable](https://img.shields.io/badge/docs-stable-blue.svg)](https://reconformat.github.io/ReconFormat.jl/stable/)
[![Docs: dev](https://img.shields.io/badge/docs-dev-blue.svg)](https://reconformat.github.io/ReconFormat.jl/dev/)

The Julia package `ReconFormat`: read and write [recon](https://github.com/reconformat/recon-spec)
simulation results (wall and meld files), from local files or over HTTP, in Julia. Compressed
melds are read with CodecZlib.jl (gzip) and CodecBzip2.jl (bzip2, for older files), which bring
their prebuilt zlib and libbzip2, and written with gzip.

**Status:** 0.1.0, the first release: reading, writing, the SciML/ModelingToolkit and Dyad
converters are done and pass recon-spec's conformance fixtures and read/write matrix. As a 0.x
version, the API may still change in a minor release (0.2); see [CHANGELOG.md](CHANGELOG.md).

The manual is at <https://reconformat.github.io/ReconFormat.jl/>: [stable](https://reconformat.github.io/ReconFormat.jl/stable/)
(the latest release) and [dev](https://reconformat.github.io/ReconFormat.jl/dev/) (main).

## Getting it

From Julia's General registry (once the 0.1.0 registration is merged):

```julia
using Pkg
Pkg.add("ReconFormat")              # or, at the pkg> prompt:  add ReconFormat
using ReconFormat
ReconFormat.version()
```

Until then, add it from GitHub: `Pkg.add(url = "https://github.com/reconformat/ReconFormat.jl")`
(`add https://github.com/reconformat/ReconFormat.jl` at the `pkg>` prompt).

Julia 1.10 (the LTS) or later is supported, on Linux and Windows (and macOS, which CI does not
cover).

## Reading

```julia
using ReconFormat, DataFrames

r = openrecon("results.mld")        # a path, a URL, bytes or an IO; a meld or a wall
tablenames(r)                       # ["T"]
t = table(r, "T")
t.variables                         # every signal and alias
readcolumn(t, "x")                  # Vector{Float64}, its transform applied
readcolumns(t, ["time", "x"])       # neighbouring blocks in one read (one Range request)
DataFrame(t)                        # every table is a Tables.jl source
fields(object(r, "params"))         # an object's fields
close(r)

w = openwall("running.wll")         # a wall still being written
refresh!(w)                         # reads the rows added since; istruncated(w) for a partial tail
```

Melds are read lazily: the header first, then each column's block when asked for, decoded
columns kept in a byte-bounded LRU cache (aliases share their signal's). gzip, bzip2 and the
shuffle filter are read; any other codec leaves the header readable and refuses the data
(`UnsupportedCodecError`), as CLARIFICATIONS 7.5 requires. `dumpcanonical(file)` prints the
canonical JSON of recon-spec's conformance fixtures, and `bin/recon-dump.jl` does it from the
command line:

```
julia --project=path/to/ReconFormat.jl path/to/ReconFormat.jl/bin/recon-dump.jl FILE|URL
```

The core the readers are built on is public too: byte sources (`bytesource`, `read(src,
offset, n)` with 0-based offsets, `URLSource` with HTTP `Range`), the msgpack decoder and
encoder (`ReconFormat.MsgPack`), and transforms (`parse_transform`, `apply_transform`).

## Writing

```julia
using ReconFormat, DataFrames

df = DataFrame(time = [0.0, 0.5, 1.0], x = [1.5, missing, 3.0])
writerecon("results.mld", df; name = "T", compress = :gzip)   # any Tables.jl table; .wll → a wall

MeldWriter("run.mld"; compress = :gzip) do w        # or WallWriter("run.wll")
    t = addtable!(w, "T")
    addsignal!(t, "time"; metadata = Dict("units" => "s"))
    addsignal!(t, "x")
    addalias!(t, "minus_x", "x"; transform = "inv")  # stored once, with its transform
    finalize!(w)                                     # declarations end; the header is written
    writecolumn!(t, "time", [0.0, 0.5])              # walls: addrow!(t, row), addrows!(t, rows)
    writecolumn!(t, "x", [1.5, 2.5])
end

wall2meld("running.wll", "results.mld"; compress = :gzip)
```

Values keep their types (`Float32` stays float 32, integers stay integers); `missing` is written
as nil, which readers return as `nothing`. Compressed melds are written with gzip, with the
shuffle filter on float columns by default; bzip2 is read but not written. A wall is readable
(and `refresh!`-able) while it is being written; a meld's offsets are 9-byte placeholders
rewritten at `close`, so melds may pass 4 GiB. `bin/recon-write.jl` is the writer recon-spec's
read/write matrix runs.

## SciML and ModelingToolkit

With OrdinaryDiffEq or ModelingToolkit loaded, package extensions (no extra dependency of
ReconFormat itself) write solutions and read tables back as time series:

```julia
using ModelingToolkit, OrdinaryDiffEqTsit5, ReconFormat

sol = solve(prob, Tsit5())
writerecon("rc.mld", sol; compress = :gzip)   # unknowns and observed variables by name (capacitor.v),
                                              # units/descriptions in vmeta, parameters as an object
A = todiffeqarray("rc.mld")                   # a DiffEqArray: A[Symbol("capacitor.v")]
f = interpolant("rc.mld", "capacitor.v")      # with DataInterpolations loaded
```

Dyad analysis results are written the same way (`writerecon("transient.mld", result)`) when
DyadInterface is loaded. See the manual's "SciML, ModelingToolkit and Dyad" page for what is
written.

## Plan

The work is phase L of the recon modernisation plan:

| Task | What | State |
|---|---|---|
| L1 | Scaffold: package, tests with Aqua.jl and JET.jl, CI, Documenter.jl docs | done |
| L2 | Core: msgpack decode and encode, byte sources (file, memory, URL with `Range`), transforms | done |
| L3 | Readers: `openmeld`, `openwall`, Tables.jl sources | done |
| L4 | Writers: `WallWriter`, `MeldWriter`, `wall2meld`, a Tables.jl sink (`writerecon`) | done |
| L5 | SciML / ModelingToolkit converter (package extensions) | done |
| L6 | Dyad converter (analysis results, no Dyad dependency) | done |
| L8 | Conformance, docs deployment, registration in General | done (0.1.0; registration pending) |
| L9 | Codecs: gzip and the shuffle filter (D12), unknown codecs refused | done (reading L3, writing L4) |

## Other implementations

The format is specified in [recon-spec](https://github.com/reconformat/recon-spec) (`SPEC.md` and
the normative `CLARIFICATIONS.md`). Other implementations:

- [pyrecon](https://github.com/reconformat/pyrecon): Python, the reference implementation
- [jrecon](https://github.com/reconformat/jrecon): Java
- [crecon](https://github.com/reconformat/crecon): C
- [tsrecon](https://github.com/reconformat/tsrecon): TypeScript, for browsers and Node
- [mrecon](https://github.com/reconformat/mrecon): MATLAB and GNU Octave

## Development

```
julia --project -e 'using Pkg; Pkg.test()'                  # all tests, Aqua and JET included
julia --project=test/sciml -e 'using Pkg; Pkg.develop(path = "."); Pkg.instantiate()'
julia --project=test/sciml test/sciml/runtests.jl            # the SciML/ModelingToolkit extensions
julia --project=docs -e 'using Pkg; Pkg.instantiate()'      # once (Julia 1.11 or later)
julia --project=docs docs/make.jl                           # docs into docs/build
```

## Licence

MIT: see [LICENSE](LICENSE). Copyright (c) 2026 CAE Tech Limited.

Its dependencies are all MIT ("Expat") licensed:

| Dependency | Used for | Licence |
|---|---|---|
| [CodecZlib.jl](https://github.com/JuliaIO/CodecZlib.jl) | gzip (reading and writing) | MIT; brings zlib (Zlib licence) through Zlib_jll |
| [CodecBzip2.jl](https://github.com/JuliaIO/CodecBzip2.jl) | bzip2 (reading older files) | MIT; brings libbzip2 (bzip2 licence, BSD-style) through Bzip2_jll |
| [TranscodingStreams.jl](https://github.com/JuliaIO/TranscodingStreams.jl) | the codecs' low-level API | MIT |
| [Tables.jl](https://github.com/JuliaData/Tables.jl) | tables in and out | MIT |
| [DataAPI.jl](https://github.com/JuliaData/DataAPI.jl) | table and column metadata | MIT |
| `Downloads`, `Mmap` | HTTP, memory-mapped files | Julia standard library (MIT) |

The package extensions' weak dependencies are loaded only if you load them yourself:
[SciMLBase.jl](https://github.com/SciML/SciMLBase.jl),
[SymbolicIndexingInterface.jl](https://github.com/SciML/SymbolicIndexingInterface.jl),
[RecursiveArrayTools.jl](https://github.com/SciML/RecursiveArrayTools.jl),
[ModelingToolkitBase.jl](https://github.com/SciML/ModelingToolkit.jl/tree/master/lib/ModelingToolkitBase)
and [DataInterpolations.jl](https://github.com/SciML/DataInterpolations.jl), all MIT. The
ModelingToolkit extension needs only ModelingToolkitBase. ModelingToolkit 11 itself (MIT) depends
on StateSelection.jl and ModelingToolkitTearing, which are AGPL-3.0 for code written since
December 2025: that matters to whoever loads full ModelingToolkit, and has no effect on
ReconFormat's own licence, which neither depends on nor ships them.
