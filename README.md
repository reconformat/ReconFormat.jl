# ReconFormat.jl

[![CI](https://github.com/reconformat/ReconFormat.jl/actions/workflows/CI.yml/badge.svg)](https://github.com/reconformat/ReconFormat.jl/actions/workflows/CI.yml)

The Julia package `ReconFormat`: read and write [recon](https://github.com/reconformat/recon-spec)
simulation results (wall and meld files), from local files or over HTTP, in pure Julia with no
binary dependencies of its own.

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

## What works so far

The core the readers and writers are built on:

```julia
using ReconFormat
src = bytesource("https://example.com/results.mld")   # or a path, bytes, or an IO
read(src, 0, 18)            # 18 bytes from the 0-based offset 0 (one HTTP Range request)

using ReconFormat.MsgPack: encode, decode, unpack_column
decode(encode(ReconDict("time" => [0.0, 0.5])))      # maps keep their order
unpack_column(encode([1.5, 2.5]))                     # ([1.5, 2.5], next): a typed column

apply_transform(parse_transform("aff(2,1)"), [1.0, 2.0])   # [3.0, 5.0]
```

## Plan

The work is phase L of the recon modernisation plan:

| Task | What | State |
|---|---|---|
| L1 | Scaffold: package, tests with Aqua.jl and JET.jl, CI, Documenter.jl docs | done |
| L2 | Core: msgpack decode and encode, byte sources (file, memory, URL with `Range`), transforms | done |
| L3 | Readers: `openmeld`, `openwall`, Tables.jl sources | |
| L4 | Writers: `WallWriter`, `MeldWriter`, `wall2meld`, a Tables.jl sink | |
| L5 | SciML / ModelingToolkit converter (package extension) | |
| L6 | Dyad converter | |
| L8 | Conformance, docs deployment, registration in General | |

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
