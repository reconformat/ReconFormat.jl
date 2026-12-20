# Writing files

```@meta
CurrentModule = ReconFormat
```

There are three ways to write recon files:

- [`writerecon`](@ref): any [Tables.jl](https://github.com/JuliaData/Tables.jl) table (a
  `DataFrame`, a `CSV.File`, an Arrow table, a named tuple of vectors) as a recon table, in one
  call;
- [`WallWriter`](@ref) and [`MeldWriter`](@ref): the writers themselves, for data that arrives a
  row at a time (walls) or a column at a time (melds), aliases, and objects;
- [`wall2meld`](@ref): a wall, typically from a finished simulation, converted to a meld.

```julia
using ReconFormat, DataFrames

df = DataFrame(time = [0.0, 0.5, 1.0], x = [1.5, missing, 3.0])
colmetadata!(df, :time, "units", "s")          # becomes the variable's vmeta
writerecon("results.mld", df; name = "T", compress = :gzip)
writerecon("results.wll", "T" => df, "U" => (a = [1, 2],); metadata = Dict("by" => "me"))
```

## The writers

Both writers work in three stages, as the other implementations' do: declare the tables, their
signals and aliases, and the objects; [`finalize!`](@ref), which writes the header; then write
the data and `close`. Every call is checked against the declarations and CLARIFICATIONS.md
(one namespace for tables and objects, 4.1, and for a table's variables, 4.2; aliases of
signals only, 5.2.1; transforms in the grammar, 8.1; metadata maps with string keys, 2.3.3; one
length per meld table, 5.3.4), so a writer cannot produce a file that breaks them. Wrong
arguments throw `ArgumentError`, calls in the wrong stage `InvalidStateException`.

```julia
MeldWriter("run.mld"; compress = :gzip, metadata = Dict("solver" => "dassl")) do w
    t = addtable!(w, "T")
    addsignal!(t, "time"; metadata = Dict("units" => "s"))
    addsignal!(t, "x")
    addalias!(t, "minus_x", "x"; transform = "inv")
    params = addobject!(w, "params")
    finalize!(w)
    writecolumn!(t, "time", [0.0, 0.1, 0.2])
    writecolumn!(t, "x", [1.0, 0.9, 0.7])
    addfields!(params; k = 2.0, name = "spring")
end

w = WallWriter("running.wll")
t = addtable!(w, "T")
addsignal!(t, "time")
addsignal!(t, "x")
finalize!(w)
for step in 1:1000
    addrow!(t, (time = step * 0.01, x = sin(step * 0.01)))   # readers see rows as they are flushed
end
close(w)
```

Values are written with the type they have: `Float64` as float 64, `Float32` as float 32
(never narrowed or widened, CLARIFICATIONS 2.2), integers in the smallest msgpack format,
`Bool`, strings, and vectors and dictionaries as msgpack arrays and maps. **`missing` (and
`nothing`) is written as nil**, the msgpack value for no value; the readers return nil as
`nothing`, so a column with missing values reads back as a `Vector{Any}` holding `nothing`
where the values were missing (`replace(column, nothing => missing)` turns them back).

A meld's header is written by `finalize!` with a 9-byte placeholder for every offset and length,
each column is written as soon as it is given, and `close` rewrites the header in place with
9-byte unsigned integers, so files may pass 4 GiB and a file left unclosed reads as missing
data (6.1, 6.4).

### Compression

Walls are never compressed (7.3). A meld written with `compress = :gzip` stores every block as an
independent gzip member (`comp: "gzip"`), with zlib (CodecZlib.jl) at level 6, mtime 0 and the
OS byte 255, so the gzip header does not depend on the platform. With compression, columns whose
values are all `Float64` (or all `Float32`), and not empty, are stored with the shuffle filter
(`"f": "shuffle"`, 7.7), which regroups their bytes so that they compress better; `shuffle =
false` turns it off, and it cannot be used without compression. bzip2 (`comp: true`) is read
but not written: CLARIFICATIONS 7.6 says writers that compress should write gzip.

```@docs
writerecon(::Any, ::Any)
ReconWriter
TableWriter
ObjectWriter
WallWriter
WallTableWriter
WallObjectWriter
MeldWriter
MeldTableWriter
MeldObjectWriter
addtable!
addobject!
addsignal!
addalias!
finalize!
addrow!
addrows!
writecolumn!
addfields!
Base.flush(::WallWriter)
Base.close(::WallWriter)
Base.close(::MeldWriter)
wall2meld
```

## The read/write matrix

`bin/recon-write.jl` is the writer recon-spec's read/write matrix (`matrix/README.md`) runs:

```
julia --project=path/to/ReconFormat.jl path/to/ReconFormat.jl/bin/recon-write.jl SCENARIO.msgpack OUT
```

`OUT` is written as a wall if it ends in `.wll`, else as a meld (exit 0; 1 if it fails, 2 for
wrong arguments). Every scenario can be written, float 32 ones included.
