# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`ReconFormat.jl` (Julia package `ReconFormat`) is the Julia implementation of the recon
simulation-results formats (wall and meld). The format is specified in `../recon-spec/SPEC.md`
plus the normative `../recon-spec/CLARIFICATIONS.md`; `../recon-spec/tools/reference_reader.py`
is an executable reference. Sibling implementations: `../pyrecon` (reference), `../jrecon`
(Java), `../crecon` (C), `../tsrecon` (TypeScript), `../mrecon` (MATLAB/Octave); each has a
CLAUDE.md. The work plan is `../PLAN.md`, phase L (L1 scaffold, L2 core, L3 readers, L4 writers,
L5 SciML/ModelingToolkit converter, L6 Dyad analysis results; L9 codecs, read in L3 and written in L4; L8 release 0.1.0, see
Releasing).

Decisions: D8 pure Julia (`reinterpret` + `ntoh` fast paths, bzip2 via CodecBzip2.jl, HTTP
Range via the `Downloads` stdlib; no PythonCall/JavaCall/ccall into crecon); D10 repo
`ReconFormat.jl`, package `ReconFormat`, to be registered in General; D11 Julia 1.10 (LTS) or
later; D12 codecs: gzip and the shuffle filter, unknown codecs refused (L9).

## Layout

- `src/ReconFormat.jl`: the module, its exports and includes. `ReconFormat.version()` is
  `pkgversion` (the version lives only in `Project.toml`). Dependencies: the stdlibs
  `Downloads` and `Mmap`, Tables.jl, DataAPI.jl (table and column metadata for `writerecon`; Tables
  depends on it already), CodecZlib.jl (gzip), CodecBzip2.jl (bzip2) and
  TranscodingStreams.jl (their low-level codec API). bzip2 is a normal dependency, not a
  package extension: an extension's weak dependency cannot be loaded from the package's own
  environment, so `bin/recon-dump.jl` (and users opening legacy files) would need another
  package installed and loaded first; Bzip2_jll is small and prebuilt everywhere.
- `src/errors.jl`: `abstract type ReconError <: Exception` and its subtypes
  `ReconFormatError(kind, msg)` (bad or truncated data; `kind` is a Symbol for code and tests
  to check, not the message: `:truncated`, `:ext`, `:invalid` (0xc1), `:trailing`, `:type`,
  `:range`; the readers add `:identifier`, `:header`, `:block`, `:codec`, `:column`,
  `:object`), `InvalidTransformError(text)`, `HttpError(status, url, msg)` (status 0 = no
  response), `SourceChangedError(url, before, after)`, `MissingDataError(msg)` (6.4, wall
  aliases of no signal), `UnsupportedCodecError(codec)` (7.5: `comp` as found),
  `UnsupportedFilterError(filter, variable)` (7.7). Wrong arguments are Base's
  `ArgumentError`; unknown table/variable/object names are `KeyError`s.
- `src/utf8.jl`: `utf8_string` = Python's "replace" (one U+FFFD per maximal ill-formed
  subpart, Unicode table 3-7), as tsrecon's TextDecoder and mrecon's `utf8_decode`. The
  `Bytes` alias (Vector{UInt8} or a contiguous view of one) is what the decoder reads in place.
- `src/dict.jl`: `ReconDict <: AbstractDict{Any,Any}`, the type of every decoded map: keys
  in insertion (file) order; setting an existing key keeps its position (repeated keys: first
  position, last value, as pyrecon's dict); keys compared with `isequal` (so 1, 1.0 and true are
  one key, as in Python); linear scan below 9 entries, a `Dict` index from 9.
- `src/msgpack.jl` (+ `column.jl`, `encode.jl`), submodule `ReconFormat.MsgPack`, not
  exported: `unpack(bytes, pos) -> (value, next)` (1-based positions in the vector), `decode`
  (exactly one value), `skipvalue`, `unpack_column`, `encode(x)` / `encode(io, x)`. nil →
  `nothing`; ints → `Int64`, or `UInt64` only above `typemax(Int64)`; float 32 stays `Float32`;
  str → `String`; bin → `Vector{UInt8}` (copied); array → `Vector{Any}`; map → `ReconDict`; ext
  and 0xc1 refused; a container longer than the bytes left is refused before allocating (each
  element ≥ 1 byte, each entry ≥ 2). Big-endian loads are `ntoh(unsafe_load(Ptr{T}))`
  (alignment 1, so unaligned is fine) under `GC.@preserve`. Other `AbstractVector{UInt8}`s are
  copied into a Vector first (positions mapped back). `unpack_column`: all float 64 / all
  float 32 / all int 64 (marker byte every 9 or 5 bytes) are read in one strided pass; mixed
  integer formats in one typed loop; anything else decoded and narrowed (`Bool`, `Float32`,
  `Int64`, `UInt64` when none negative, `Float64` when every value is exact, else
  `Vector{Any}`; empty → `Any[]`). `encode`: Float64 always float 64, Float32/Float16 float 32,
  integers smallest format by value (any Integer type, 64-bit range), strings must be valid
  UTF-8, `AbstractVector{UInt8}` is bin, other vectors/tuples arrays (Float64/Float32 vectors
  in one buffer), `AbstractDict`/`NamedTuple` maps in iteration order, `missing` → nil.
- `src/source.jl`: `abstract type ByteSource`; `read(src, offset, n)` with **0-based** offsets
  (recon's own), short only at the end, a fresh `Vector{UInt8}`; `sourcesize` (`nothing` if
  unknowable), `close`, `readexactly` (`:truncated`). `BytesSource` (not copied), `IOSource`
  (seek + read under a lock; size asked each time, so a growing wall is seen; `own = true`
  closes the stream), `bytesource(x)` (URL string, path (`mmap = true` → BytesSource over
  `Mmap.mmap`), bytes, IO, a source; `bytesource(f, x)` closes after).
- `src/url.jl`: `URLSource` (mutable, a `ReentrantLock` around everything), as tsrecon's
  `fromUrl`: the first read starting within `prefetch` (64 KiB) fetches `[0, max(prefetch,
  end))` and keeps it; 200 = Range ignored → keep the whole body; 206 → Content-Range start
  must match (else `:range`), its total is the size; a short 206 not reaching the end is
  completed by more requests; 416 = end of file (an `HttpError` if Content-Range says the file
  is longer); ETag, else Last-Modified, must not change (`SourceChangedError`); other statuses
  `HttpError`; `Downloads.request(...; throw = false)`, a `RequestError` → `HttpError(0, ...)`.
  Downloads lowercases header names and resets them per redirect hop. `sourcesize`: Content-Range
  total, else a HEAD's Content-Length (not with Content-Encoding). `src.requests` counts requests.
- `src/transform.jl`: `Transform` = `InvTransform()` | `AffTransform(scale, offset)`;
  `parse_transform` (strip U+0020 only, regex with `\A`/`\z` (PCRE's `$` matches before a
  final newline), `parse(Float64)` is locale-free; Julia refuses out-of-range numbers, so those
  go through a 256-bit BigFloat → ±Inf / ±0.0 as Python's float()), `nothing`/""/spaces →
  `nothing`; `transform_string` (Julia's shortest round-trip `string(::Float64)`, e.g.
  `aff(0.1,1.0e21)`; non-finite refused); `apply_transform(t, x)`: Bool not/unchanged; integers
  negate exactly to Int64, or Int128 when Int64 cannot hold it (mrecon gives doubles there,
  tsrecon bigints); floats negate in their type; `aff` = `Float64(x)*s + o`, unfused. A vector
  argument is a column (typed in, typed out; `Vector{Any}` element by element, where nested
  vectors, maps, strings, `nothing` are unchanged).
- Readers (L3), siblings' semantics (tsrecon's `meld.ts`/`wall.ts`, mrecon's classes):
  - `src/common.jl`: abstract `ReconFile`/`ReconTable`/`ReconObject`, the generic functions
    and their docstrings (`tablenames`, `table`, `tableof`, `variablemetadata`,
    `transformof`, `isavailable`, `readcolumn` (= `t[v]`), `readcolumns`, `rowcount`,
    `fields`, ...), `readheader` (one `headerread` read, 64 KiB, a second for a bigger
    header), `asmap` (3.3: absent/nil/{}/non-map alike), `present` (transform applied, always
    the caller's copy), `parsed_transform` (an invalid or non-string `t` → `@warn` once per
    variable, read untransformed, 8.3). Names that are not strings are skipped; repeated
    names in `vars`/`sigs`: the first wins; `""`/spaces `t` = none. Readers have public fields
    (`format`, `metadata`, `codec`, `tables`, `objects`; tables `name`, `metadata`,
    `variables`; walls `signals`, `aliases`) rather than accessor functions, so nothing
    clashes with DataFrames' exported `metadata`/`transform`.
  - `src/meld.jl`: `openmeld(x; cachebytes = 64 MiB, headerread, bytesource kwargs...)` →
    `MeldReader` (`codec`: `:none`, `:gzip`, `:bzip2`, or `comp` itself when unknown).
    `i`/`l` must be `Int64 ≥ 0` (a uint 64 above 2^63-1, a placeholder, a negative or a Bool
    → missing, `MissingDataError`, as tsrecon). Order of refusals on a read: missing data,
    filter (`f` absent/nil = none; else `"shuffle"` with a string comp, otherwise
    `UnsupportedFilterError`), codec, block overlapping the header (`:block`), past the end
    (`:truncated` from `readexactly`). Columns decode with `MsgPack.unpack_column` (bytes after
    the array → `:column`); objects with `decode` (not a map → `:object`) each time, `f` ignored.
    `src/cache.jl`: `Block(offset, length, shuffle)` is the key of a byte-bounded LRU
    (`columnbytes`: `sizeof`, or 16 a value when boxed; a column bigger than the limit is not
    kept; eviction is an O(n) `argmin` over last-use stamps) under the reader's lock; `hits`
    and `misses` count. `readcolumns` → `columnsof`: uncached blocks sorted, runs whose next
    block starts within 16 KiB of the run's end read with one `readexactly`, each block then
    decompressed and decoded from a view. Concurrent reads of one block are not merged (each
    reads it; the cache keeps the last).
  - `src/codec.jl`: `codec_of` (`comp === true` only: `1` is not bzip2), `decompress` →
    `inflate(codec, raw, limit, name)` driving `TranscodingStreams.initialize/startproc/process/
    finalize` on a `GzipDecompressor`/`Bzip2Decompressor` into a buffer grown by doubling up
    to `limit` (gzip: `1032n + 4096`, deflate's bound, as crecon; ISIZE never used; bzip2:
    no ratio limit, it can exceed 10^6:1 legitimately); the stream must end exactly at the
    block's end (trailing bytes, a second member, truncation, bad CRC/ISIZE → `:codec`); magic
    bytes checked first. `unshuffle` (7.7): array header, plane 1 all `CB` (9-byte records) or
    all `CA` (5), planes copied straight into a `Vector{Float64}`/`Vector{Float32}` through a
    `reinterpret`ed w×n byte matrix (byte order by `ENDIAN_BOM`); n = 0 → `Any[]` (as
    `unpack_column`); anything else `:column`.
  - `src/wall.jl`: `openwall(x)` reads the whole source once (`read(src, 0, typemax)`), then
    `parse!` walks entries; `refresh!` reads from `w.position` to the end and continues.
    Fast path for `{fixmap 1: str key of a table → array}`: the key's bytes compared with each
    table's name, the array length checked, every value `skipvalue`d (9.3: nothing added from a
    bad entry), then pushed with typed loads into per-signal `ColumnBuilder`s (a typed vector
    of Float64/Float32/Int64/Bool until a value of another type arrives, then `Vector{Any}`;
    `snapshot` runs `MsgPack.narrow` on that, so a wall column has the type a meld column of
    the same values has). Anything else is `decode`d: several keys read in turn, undeclared
    names skipped, objects' fields merged (5.1.5). Partial tail → `truncated` (recomputed each
    read); a bad complete entry → `corrupt` + `@warn`, nothing read after it, ever. Objects
    named like a table are dropped (4.1). Aliases of aliases or unknown names are unavailable.
    100 000 rows × 20 doubles (18 MiB) read in about 0.1 s.
  - `src/tables.jl`: `Tables.columns(t)` reads the available variables with `readcolumns`
    into a `ReconColumns <: Tables.AbstractColumns` (names as Symbols); columns of different
    lengths → `:column`. Use `getfield` inside it (AbstractColumns overloads getproperty).
  - `src/dump.jl`: `openrecon` (identifier → meld or wall), `canonical(file)` (a `ReconDict`
    tree; unavailable variables/objects left out, as mrecon's dump), `dumpcanonical`
    (`writejson`: `print(::Float64)` always has `.` or `e`, so whole doubles ≥ 2^53 do not read
    back as integers; Float32 widened; NaN/Infinity/-Infinity as Python's json; only `"`, `\\`
    and < 0x20 escaped; non-string keys as Python's json writes them), `dump_main(args)` for
    `bin/recon-dump.jl` (exit 0, 1 unreadable, 2 usage; a truncated wall warns on stderr).
- Writers (L4, with the writing half of L9), siblings' semantics (tsrecon's `write.ts`, mrecon's
  classes):
  - `src/writer.jl`: abstract `ReconWriter`/`TableWriter`/`ObjectWriter`. Three stages: declare
    (`addtable!`, `addobject!`, `addsignal!(t, name; metadata)`, `addalias!(t, name, of;
    transform, metadata)`), `finalize!` (writes the header), data, `close`. `VariableDecl`
    (`of` = nothing for a signal). Checks: names non-empty valid UTF-8 strings (Symbols
    accepted); 4.1 tables+objects one namespace (`claim!`), 4.2 variables; aliases of declared
    signals only; `checktransform` (string checked with `parse_transform`, `""` = none, never
    written; a `Transform` via `transform_string`); `checkmetadata` → `ReconDict` with String
    keys (Symbols converted, others refused), encoded once to refuse what msgpack cannot hold.
    Wrong arguments `ArgumentError`, wrong stage `InvalidStateException` (state `:defining`,
    `:writing`, `:closed`). `destination`: a path is opened (and closed by the writer), an IO
    is left open. Do-block constructors (`withwriter`): if `f` throws, `close(w; allowmissing =
    true)` and rethrow. fmeta/tmeta/vmeta always written (vmeta: only variables given
    metadata); walls `sigs`/`als` always; melds `comp` always (`false` or `"gzip"`).
  - `WallWriter(dest; metadata, flushbytes = 64 KiB)`: entries encoded into `scratch` (a
    refused entry leaves nothing, 9.3), appended to `pending`, written and `flush`ed to the IO
    at `flushbytes` (0 = every entry) or `flush(w)`, so readers see flushed rows. `addrow!`
    (vector/tuple in signal order, or named tuple/dict by name: every signal, nothing else),
    `addrows!` (matrix rows as views, a Tables.jl table by column name via `signalcolumns`, or
    any iterable of rows), `addfields!` (one field entry per call).
  - `MeldWriter(dest; metadata, compress = :none|:gzip, shuffle = compress !== :none)`: the IO
    must be seekable. `finalize!` writes the header with every `i`/`l` as `PLACEHOLDER`
    (fixstr `"????????"`, 9 bytes, not an integer: an unclosed file reads as missing, 6.4),
    reserving `"f": "shuffle"` on every variable when shuffling. `writecolumn!` once per signal,
    one length per table; the block is written at once at `position(io)` (so a test can `seek`
    past 4 GiB, as pyrecon's test_large does); `Location(offset, length, shuffled)`. Shuffled:
    non-empty columns whose values are all Float64 or all Float32 (`floatcolumn`; empty columns
    never). `addfields!` merges into the object's map (5.1.5), written as its block at `close`
    (an object never given fields is `{}`; siblings write objects once instead). `close`:
    unwritten signals → `InvalidStateException` unless `allowmissing` (header then left with
    placeholders); else object blocks, header rebuilt with `UInt64Field` (always `cf` + 8
    bytes), the `f` dropped where not shuffled (aliases follow their signal), length field
    rewritten, zeros up to the old reserved end (6.2, 6.3), IO positioned at the end.
  - `src/codec.jl` (writing): `gzip_member` (CodecZlib `GzipCompressor` level 6; zlib writes
    mtime 0 and no name, byte 10 (OS) set to 255 as Python's gzip and crecon), `shuffle_column`
    (array header, marker plane, then big-endian byte planes taken by shifting the native
    integer, so endianness-free). bzip2 is not written (D12: writers that compress SHOULD write
    gzip; as tsrecon and mrecon).
  - `src/sink.jl`: `wall2meld(wall, dest; compress, shuffle)` (a `Wall` or anything `openwall`
    opens): signals written from `storedcolumn` (wall.jl: the builder's values un-narrowed, so
    an Int64 among floats stays an integer and Float32 stays float 32), cut to the shortest
    column; aliases of no signal or with invalid (or non-string) transforms left out with a
    `@warn`; objects' merged fields. `writerecon(dest, table; name = "data")` /
    `writerecon(dest, name => table, ...; format (:meld/:wall, default by `.wll`), metadata,
    objects, compress, shuffle, flushbytes)`: each column a signal; table and column metadata
    through DataAPI.jl (`metadata`/`colmetadata`, keys sorted) → tmeta/vmeta.
  - `src/scenario.jl`: `write_scenario` and `write_main(args)` for `bin/recon-write.jl`, the
    S3 read/write matrix writer (`SCENARIO.msgpack OUT`, `.wll` → wall; exit 0, 1 failed, 2
    usage; never 3: float32 scenarios are written as Float32 values).
  - `missing` and `nothing` are written as nil (readers return `nothing`).
- SciML, ModelingToolkit and DataInterpolations (L5), as package extensions (`[weakdeps]`,
  `ext/`), so the core depends on none of them:
  - `src/data.jl` (core): `ReconData` (tables, objects, fmeta), `ReconDataTable <:
    Tables.AbstractColumns` (internal `ReconDataColumn`s: name, values, vmeta, `of`/`transform`
    for an alias; Tables.jl + DataAPI metadata read support, so `DataFrame(t)` keeps metadata;
    `aliasof`/`transformof` methods), `ReconDataObject` (fields, ometa);
    `writerecon(dest, ::ReconData; metadata)`; `writetables!` (sink.jl) declares a
    `ReconDataTable`'s alias columns with `addalias!` and writes only its signals. The public
    stubs `recondata`, `recontable`, `todiffeqarray`, `interpolant`, `interpolants` have
    docstrings and no methods in the core; a MethodError on one prints which extension to load
    (`register_error_hint` in `__init__`). Internal hooks the extensions share, dispatched on
    the system type: `symbolmeta`, `systemname`, `keepparameter`, `observedaliases`.
    `unitstring` (duck-typed: strings as given; otherwise `string(u)` rewritten in Modelica
    syntax, `1.0 m s⁻¹`/`m s^-1` → `m/s`, `W/(m2.K)`; a scaled or fractional unit kept as
    printed). `timeseries(x; tablename, time)` (path, file, table, ReconData, any Tables.jl
    table → time name, time, names, real columns, numeric "parameters" fields).
  - `ext/ReconFormatSciMLExt.jl` (SciMLBase + SymbolicIndexingInterface + RecursiveArrayTools):
    `recondata(sol)` through SII only (names `getname` with `₊` → `.`, `strip_prefix`; unknowns
    `variable_symbols`, observed = `all_variable_symbols` minus those; one `getsym` call per
    group, or `sol(saveat; idxs)`; arrays expanded per element; `save_idxs` → the saved states
    only (`saved_subsystem.state_map`), observed off; no names → `u[i]`); parameters via
    `getp` (numbers, strings, numeric vectors), timeseries parameters as
    `"<name>_discretes_<k>"` tables from `sol.discretes`; fmeta from the solution;
    `EnsembleSolution` → `<name>_<i>`/`parameters_<i>`. `writerecon(dest, sol)` splits writer
    keywords (`format`, `compress`, `shuffle`, `flushbytes`) from conversion ones.
    `todiffeqarray` → `DiffEqArray(u, t[, p]; variables, parameters, independent_variables)`.
  - `ext/ReconFormatMTKExt.jl` (ModelingToolkitBase + SII; MTK 11 re-exports MTKBase): the
    hooks for `MTKB.AbstractSystem`: `getunit`/`getdescription`/`getbounds`/`isinput`/`isoutput`
    → `units`/`desc`/`min`/`max`/`causality`; `Initial(x)` parameters dropped; aliases from
    `observed(sys)` equations whose rhs has one variable, an unknown, and is linear in it with
    constant coefficients (`Symbolics.linear_expansion`).
  - `src/dyad.jl` (core, L6): Dyad is only in JuliaHub's closed registry, so no dependency of
    any kind (weak or hard) and no CI job needing JuliaHub. `isdyadresult(x)`: DyadInterface
    loaded (`Base.root_module_exists` of `DYADINTERFACE`, its PkgId by UUID 99806f68-...),
    `x`'s type defined in it, and its `rebuild_sol` has a method for it (a spec is not a
    result). `dyaddata` → `recondata(rebuild_sol(x); strip_prefix = "model", metadata =
    {"dyad": dyadmeta(x)})` through `invokelatest`; `dyadmeta`: `analysis` (type), `spec`
    (type) and the spec's Real/String/Symbol fields. Catch-all `recondata(x)`/`recontable(x)`
    take a Dyad result, else throw a `MethodError` (the extension hint still prints);
    `writerecon(dest, x)` (sink.jl) checks `isdyadresult` first (`writedyad` splits writer
    keywords). The SciML extension's `strip_prefix = :common` (`commonprefix`: the component
    path shared by every variable and kept parameter, nothing if one is top level; not Dyad's
    default, since a model of one component would lose that component's name too) and `units
    = Dict(name => unit)` (`applyunits!`, names as written; table columns and the parameters'
    ometa) serve Dyad, whose generated code has no units on the variables (docstrings not
    parsed). Tests: `test/test_dyad.jl` (main suite: a stand-in DyadInterface package with the
    real UUID, no SciML) and `test/sciml/test_dyad.jl` (MTK component written as Dyad 3.6
    generates it, the stand-in's result wrapping its solution).
  - `ext/ReconFormatDataInterpolationsExt.jl`: `interpolant`/`interpolants` (kinds `:linear`,
    `:constant`, `:quadratic`, `:cubic`, `:akima`, `:pchip`; repeated times reduced to the last
    or first of each run).
  - Tests in their own environment `test/sciml/` (Project.toml, `runtests.jl`,
    `test_solutions.jl` with SymbolCache/plain problems, `test_mtk.jl` with ModelingToolkit
    11 + DynamicQuantities units (SI units keep base dimensions only: a volt is written
    `m2.kg/(s3.A)`), a DAE (Rodas5P; its initialization needs OrdinaryDiffEqNonlinearSolve)
    and `@discretes` (named in the callback's `discrete_parameters`), `test_dyad.jl`), run by CI's
    `extensions` job after `Pkg.develop(path = ".")`; the main `test/` never loads them.
- `test/runtests.jl` includes `helpers.jl` (`caught`, `errkind`, `hexbytes`, `widen32`,
  `check_source`: the contract every source keeps) then each `test/test_*.jl` (one testset
  each); `RECON_TEST_ONLY=name` runs only `test_name.jl`. `helpers.jl` also has `buildmeld`
  (tables of `(name, block, toff extras)`, a block object given twice is stored once, header
  length iterated to a fixed point), `buildwall`/`wallentry`, `CountingSource` (counts reads),
  `shuffled` (a test shuffler), `jsonmatch`/`checksmatch` (recon-spec's compare.py), and for the
  writers `rawheader`, `meldbytes`/`wallbytes` (a do-block written to an IOBuffer), `quiet`
  (logging off). `test_writers.jl` (round trips, flushing a growing wall read mid-write, gzip and
  the shuffle at n = 0/1/15/16/70 000, header shrink + zero padding, offsets past 4 GiB through a
  `SparseIO`/`SparseSource` that store only the bytes written, missing data, misuse),
  `test_rewrite.jl` (every fixture rewritten: walls as walls and through `wall2meld`, melds as
  signals, each uncompressed/gzip/gzip without shuffle, compared with expected.json; with
  `RECON_TEST_PYTHON` set to a Python with msgpack, `RECON_SPEC` (default `../recon-spec`)'s
  `reference_reader.py` reads written files), `test_sink.jl` (`writerecon` round trips through
  DataFrames with missing/Int/Float32/Bool/String columns and metadata, `write_main`).
  `test_quality.jl` runs Aqua.jl
  (`Aqua.test_all`) and JET.jl (`JET.test_package`, this package's modules only).
- `test/data/msgpack_corpus.msgpack` (from `make_msgpack_corpus.py`, seeded; regenerate with
  the pyvenv's python): ~800 random msgpack inputs in every format (non-canonical ones, invalid
  UTF-8, repeated keys, truncated and corrupted copies) with Python msgpack's canonical
  re-encoding or nil for "refused"; `test_msgpack_decode.jl` requires exact agreement.
- `test/fixtures/` is a verbatim copy of `../recon-spec/fixtures` at recon-spec 7e7793b
  (refresh with `cp -r ../recon-spec/fixtures/. test/fixtures/`; `.gitattributes` keeps it
  byte for byte). `test_fixtures.jl` runs all 23 from a path and from bytes through
  `dumpcanonical` + JSON.jl, `data_only` (header opens, data refused) and error fixtures too.
- `test/test_url.jl` runs only with `RECON_TEST_HTTP` (the base URL of `test/http_server.py`,
  which CI starts over data.bin/small.bin/empty.bin it writes; modes range, norange, short,
  nototal, changing, badrange, status/CODE; CI copies test/fixtures to `fixtures/` for the
  reader tests). In GitHub Actions a missing server fails.
- Test-only dependencies are `[extras]` + `[targets]` in `Project.toml` (works on 1.10; no
  `test/Project.toml`). Every dependency, test-only ones and stdlibs included, has a `[compat]`
  bound (Aqua checks it). JET's compat spans 0.9 (Julia 1.10/1.11) to 0.13 (1.12+): each Julia
  gets its own JET.
- `docs/`: Documenter.jl. `docs/Project.toml` points at this checkout with `[sources]`, which
  needs Julia 1.11+ (CI builds docs on the current release). `checkdocs = :all`: every
  docstring must appear in the manual. `deploydocs` pushes to the `gh-pages` branch with
  `GITHUB_TOKEN` (no deploy key): main as `dev/`, tags `vX.Y.Z` as `vX.Y.Z/` and `stable/`,
  served by GitHub Pages at https://reconformat.github.io/ReconFormat.jl/.

## Commands

```
julia --project -e 'using Pkg; Pkg.test()'                  # everything, Aqua and JET included
RECON_TEST_ONLY=version julia --project -e 'using Pkg; Pkg.test()'
julia --project=test/sciml -e 'using Pkg; Pkg.develop(path = "."); Pkg.instantiate()'
julia --project=test/sciml test/sciml/runtests.jl            # the extensions (ModelingToolkit: slow to precompile)
julia --project=docs -e 'using Pkg; Pkg.instantiate()'
julia --project=docs docs/make.jl
# recon-spec's checker, from ../recon-spec (MSYS_NO_PATHCONV=1 in Git Bash; ~2 min, Julia starts per fixture):
python tools/check.py julia --startup-file=no --project=../ReconFormat.jl ../ReconFormat.jl/bin/recon-dump.jl
# The S3 read/write matrix, from ../recon-spec (MSYS_NO_PATHCONV=1; ~3 min):
python tools/matrix.py --writer "reference=python tools/reference_writer.py" \
  --writer "julia=julia --startup-file=no --project=../ReconFormat.jl ../ReconFormat.jl/bin/recon-write.jl" \
  --reader "reference=python tools/reference_reader.py" \
  --reader "julia=julia --startup-file=no --project=../ReconFormat.jl ../ReconFormat.jl/bin/recon-dump.jl"
```

### Local machine notes

- There is no Julia 1.10 locally: CI covers it. Avoid APIs newer than 1.10 (check docstrings
  for "compat" notes: no `public` keyword (1.11), no `Base.Fix` (1.12)). `const` fields in
  mutable structs (1.8) are fine.
- Python files written from scripts on Windows: pass `encoding="utf-8"` (the default is
  cp1252 and garbles non-ASCII).
- `Mmap` on Windows: a mapped file cannot be deleted until the mapping is collected
  (`finalize` on the array does not release it), so mmap tests use a file in the repo.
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
windows-latest (julia-actions setup-julia, cache, julia-buildpkg, julia-runtest; each job first
writes the URL test files and starts `test/http_server.py` on port 8765), an `extensions` job
(test/sciml on Julia 1.10 and 1 on Ubuntu, 1 on Windows), and a docs
job (built, doctests run, uploaded as an artifact, and deployed to `gh-pages` on pushes to main
and `v*` tags and on manual runs; `permissions: contents: write, statuses: write` for that job
only). Runs on every pull request whatever its base (stacked PRs), on pushes to main and `v*`
tags; a new push cancels a PR's older runs. `TagBot.yml` (JuliaRegistries/TagBot, started by
JuliaTagBot's comment on the TagBot issue) and `CompatHelper.yml` (daily; its PRs, opened with
`GITHUB_TOKEN`, start no CI by themselves: close and reopen one) use `GITHUB_TOKEN` only.

## Releasing

The version lives only in `Project.toml`; `CHANGELOG.md` lists each release.

1. In a PR: set `version` in `Project.toml` (no `-DEV`), move the CHANGELOG's entries under it,
   check every dependency, weak dependency and extra still has a `[compat]` bound (Aqua checks
   it) and there is no `[sources]` in the root `Project.toml` (General refuses it). Merge when CI
   (tests, extensions, docs) is green.
2. Register it. Once only: install the JuliaRegistrator GitHub App on the reconformat
   organisation (https://github.com/apps/julia-registrator, for this repo at least); without it,
   sign in to https://juliahub.com/ui/Registrator (or the Registrator web UI) and register
   `https://github.com/reconformat/ReconFormat.jl` from there. Then comment on the merge commit on
   main (or on an issue):

   ```
   @JuliaRegistrator register
   ```

   Registrator opens a pull request on JuliaRegistries/General. A new package waits three days
   before it is auto-merged (later versions about 15 minutes), if RegistryCI's checks pass;
   General's reviewers may comment on the name or anything else there.
3. When the General PR merges, JuliaTagBot comments on this repo's TagBot issue and TagBot
   (`TagBot.yml`) tags the commit `vX.Y.Z` and makes the GitHub release. A tag pushed with
   `GITHUB_TOKEN` starts no workflow, so deploy the release's docs (`stable/`) by hand:
   `gh workflow run CI.yml --repo reconformat/ReconFormat.jl --ref vX.Y.Z` (Documenter deploys
   tags on `workflow_dispatch`). An SSH deploy key (public half as a write deploy key, private
   half base64 in a `DOCUMENTER_KEY` secret, passed to TagBot as `ssh:`) would make TagBot's push
   start CI on its own.
4. Set `version` to the next `X.Y.Z-DEV` on main if work continues before the next release.
