# ReconFormat.jl

[![CI](https://github.com/reconformat/ReconFormat.jl/actions/workflows/CI.yml/badge.svg)](https://github.com/reconformat/ReconFormat.jl/actions/workflows/CI.yml)

The Julia package `ReconFormat`: read and write [recon](https://github.com/reconformat/recon-spec)
simulation results (wall and meld files), from local files or over HTTP, in Julia. Compressed
melds are decompressed with CodecZlib.jl (gzip) and CodecBzip2.jl (bzip2, for older files),
which bring their prebuilt zlib and libbzip2.

**Status:** in development and not yet registered. Nothing here is a stable API yet. See
[Plan](#plan) for what is done.

## Getting it

Until the first release, add it from GitHub:

```julia
using Pkg
Pkg.add(url = "https://github.com/reconformat/ReconFormat.jl")
using ReconFormat
ReconFormat.version()
```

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

## Plan

The work is phase L of the recon modernisation plan:

| Task | What | State |
|---|---|---|
| L1 | Scaffold: package, tests with Aqua.jl and JET.jl, CI, Documenter.jl docs | done |
| L2 | Core: msgpack decode and encode, byte sources (file, memory, URL with `Range`), transforms | done |
| L3 | Readers: `openmeld`, `openwall`, Tables.jl sources | done |
| L4 | Writers: `WallWriter`, `MeldWriter`, `wall2meld`, a Tables.jl sink | |
| L5 | SciML / ModelingToolkit converter (package extension) | |
| L6 | Dyad converter | |
| L8 | Conformance, docs deployment, registration in General | |
| L9 | Codecs: gzip and the shuffle filter (D12), unknown codecs refused | reading done (L3); writing with L4 |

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
julia --project=docs -e 'using Pkg; Pkg.instantiate()'      # once (Julia 1.11 or later)
julia --project=docs docs/make.jl                           # docs into docs/build
```

## Licence

MIT: see [LICENSE](LICENSE). Copyright (c) 2026 CAE Tech Limited.
