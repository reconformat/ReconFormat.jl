# Changelog

All notable changes to ReconFormat.jl. Versions follow [semantic versioning](https://semver.org/);
before 1.0, a minor release (0.2) may change the API.

## 0.1.0 (unreleased)

The first release, for registration in Julia's General registry.

- Reading: `openrecon`, `openmeld` (lazy columns, a byte-bounded LRU cache, neighbouring blocks
  read together) and `openwall` (`refresh!` for a wall still being written, truncated tails
  reported); from paths (optionally memory-mapped), bytes, streams and URLs (HTTP `Range`, with
  a fallback for servers that ignore it and an ETag/Last-Modified check). Every table is a
  Tables.jl source.
- Writing: `WallWriter`, `MeldWriter` (offsets rewritten at `close`, so melds may pass 4 GiB),
  `wall2meld`, and `writerecon` for any Tables.jl table, with table and column metadata through
  DataAPI.jl.
- Codecs (recon-spec D12): gzip and the shuffle filter read and written, bzip2 read; unknown
  codecs leave the header readable and refuse the data.
- Package extensions: SciML solutions (`recondata`, `writerecon(dest, sol)`, `todiffeqarray`),
  ModelingToolkit metadata (units, descriptions, bounds, causality, aliases), and
  DataInterpolations (`interpolant`, `interpolants`). Dyad analysis results are written through
  the SciML extension without any dependency on Dyad.
- Command-line entry points for recon-spec's conformance checker and read/write matrix:
  `bin/recon-dump.jl` and `bin/recon-write.jl`.
- Julia 1.10 (LTS) or later.
