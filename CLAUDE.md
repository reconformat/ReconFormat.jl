# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`ReconFormat.jl` (Julia package `ReconFormat`) is the Julia implementation of the recon
simulation-results formats (wall and meld). The format is specified in `../recon-spec/SPEC.md`
plus the normative `../recon-spec/CLARIFICATIONS.md`; `../recon-spec/tools/reference_reader.py`
is an executable reference. Sibling implementations: `../pyrecon` (reference), `../jrecon`
(Java), `../crecon` (C), `../tsrecon` (TypeScript), `../mrecon` (MATLAB/Octave); each has a
CLAUDE.md. The work plan is `../PLAN.md`, phase L (L1 scaffold done).

Decisions: D8 pure Julia (`reinterpret` + `ntoh` fast paths, bzip2 via CodecBzip2.jl, HTTP
Range via the `Downloads` stdlib; no PythonCall/JavaCall/ccall into crecon); D10 repo
`ReconFormat.jl`, package `ReconFormat`, to be registered in General; D11 Julia 1.10 (LTS) or
later; D12 codecs: gzip and the shuffle filter, unknown codecs refused (L9).

## Layout

- `src/ReconFormat.jl`: the module. `ReconFormat.version()` is `pkgversion` (the version lives
  only in `Project.toml`).
- `test/runtests.jl` includes each `test/test_*.jl` (one testset each);
  `RECON_TEST_ONLY=name` runs only `test_name.jl`. `test_quality.jl` runs Aqua.jl
  (`Aqua.test_all`) and JET.jl (`JET.test_package`, this package's modules only).
- Test-only dependencies are `[extras]` + `[targets]` in `Project.toml` (works on 1.10; no
  `test/Project.toml`). Every dependency, test-only ones and stdlibs included, has a `[compat]`
  bound (Aqua checks it). JET's compat spans 0.9 (Julia 1.10/1.11) to 0.13 (1.12+): each Julia
  gets its own JET.
- `docs/`: Documenter.jl. `docs/Project.toml` points at this checkout with `[sources]`, which
  needs Julia 1.11+ (CI builds docs on the current release). `checkdocs = :all`: every
  docstring must appear in the manual. Not deployed yet: `deploydocs` comes with L8.

## Commands

```
julia --project -e 'using Pkg; Pkg.test()'                  # everything, Aqua and JET included
RECON_TEST_ONLY=version julia --project -e 'using Pkg; Pkg.test()'
julia --project=docs -e 'using Pkg; Pkg.instantiate()'
julia --project=docs docs/make.jl
```

### Local machine notes

- There is no Julia 1.10 locally: CI covers it. Avoid APIs newer than 1.10 (check docstrings
  for "compat" notes; e.g. `public`, `@lock` on 1.10 is fine, `Base.Fix` with an index is 1.12).
- Memory is tight: run one Julia process at a time, never in the background, with
  `JULIA_NUM_PRECOMPILE_TASKS=2 JULIA_NUM_THREADS=1`, and do not keep a REPL alive. Use a
  scratch `JULIA_DEPOT_PATH` so packages do not land in the user's home.
- Never start an HTTP server on the user's machine: URL tests run in CI only.

## Conventions

- Every source file (Julia, YAML, Python) starts with `# Copyright (c) 2026 CAE Tech Limited`
  and `# SPDX-License-Identifier: MIT`.
- Commits start with the ClickUp task id (`CU-xxxxxxxxx L<n>: ...`).
- No macOS in CI (free-plan runners never start).

## CI

`.github/workflows/CI.yml`: tests on Julia 1.10 and 1 (current release) on ubuntu-latest and
windows-latest (julia-actions setup-julia, cache, julia-buildpkg, julia-runtest), and a docs
job (built, doctests run, uploaded as an artifact). Runs on every pull request whatever its
base (stacked PRs) and on pushes to main; a new push cancels a PR's older runs.
