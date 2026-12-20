# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Writing wall and meld files (L4), as the sibling implementations do: declare the tables, their
# signals and aliases, and the objects; finalize! (the header is written); write the data;
# close. Every call is checked against the declarations, so a writer cannot produce a file that
# breaks CLARIFICATIONS.md.

"""
    ReconWriter

A recon file being written: a [`WallWriter`](@ref) or a [`MeldWriter`](@ref). Each works in
three stages:

1. declare: [`addtable!`](@ref), [`addsignal!`](@ref), [`addalias!`](@ref),
   [`addobject!`](@ref), with metadata at every level;
2. [`finalize!`](@ref): no more declarations; the header is written;
3. data: [`addrow!`](@ref)/[`addrows!`](@ref) (walls) or [`writecolumn!`](@ref) (melds), and
   [`addfields!`](@ref) (both); then `close`.

A writer is not safe to use from several tasks at once.
"""
abstract type ReconWriter end

"""
    TableWriter

A table of a [`ReconWriter`](@ref): a [`WallTableWriter`](@ref) or a
[`MeldTableWriter`](@ref), as [`addtable!`](@ref) returns it. Field `name`.
"""
abstract type TableWriter end

"""
    ObjectWriter

An object of a [`ReconWriter`](@ref): a [`WallObjectWriter`](@ref) or a
[`MeldObjectWriter`](@ref), as [`addobject!`](@ref) returns it. Field `name`.
"""
abstract type ObjectWriter end

# A declared variable: a signal (of === nothing) or an alias of the signal `of`
struct VariableDecl
    name::String
    metadata::Union{ReconDict,Nothing}
    of::Union{String,Nothing}
    transform::Union{String,Nothing}
end

# ---------------------------------------------------------------- checks

function checkname(name, what::String)::String
    name isa Union{AbstractString,Symbol} ||
        throw(ArgumentError("a $what name must be a string, not a $(typeof(name))"))
    s = name isa Symbol ? String(name) : string(name)::String
    isempty(s) && throw(ArgumentError("a $what name must not be empty (4.3)"))
    isvalid(s) || throw(ArgumentError("the $what name $(repr(s)) is not valid UTF-8 (2.1.1)"))
    return s
end

metakey(k::Union{AbstractString,Symbol}, ::String) = String(k)
metakey(k, what::String) =
    throw(ArgumentError("the metadata of $what has a key that is not a string: $(repr(k)) (2.3.3)"))

# Metadata as written: a map with string keys (Symbols become strings), checked now by encoding
# it, so a value msgpack cannot hold is refused at declaration rather than at close. nothing is
# no metadata.
function checkmetadata(m, what::String)::Union{ReconDict,Nothing}
    m === nothing && return nothing
    m isa Union{AbstractDict,NamedTuple} ||
        throw(ArgumentError("the metadata of $what must be a dictionary or a named tuple, not a $(typeof(m))"))
    d = ReconDict()
    for (k, v) in pairs(m)
        d[metakey(k, what)] = v
    end
    MsgPack.encode(d)
    return d
end

# Fields of an object, as metadata are: string keys, any values msgpack holds
checkfields(f, what::String) = something(checkmetadata(f, what), ReconDict())

# The transform to store: nothing for none (an empty string is none, and is never written:
# 8.1.4); a string is checked against the grammar (8.1, InvalidTransformError), a Transform
# written with transform_string
function checktransform(t)::Union{String,Nothing}
    t === nothing && return nothing
    t isa Transform && return transform_string(t)
    t isa AbstractString ||
        throw(ArgumentError("a transform must be a string or a Transform, not a $(typeof(t))"))
    s = String(t)
    return parse_transform(s) === nothing ? nothing : s
end

function checkdefining(w::ReconWriter)
    w.state === :defining && return nothing
    throw(InvalidStateException("the writer is finalized: nothing more can be declared", w.state))
end

function checkwriting(w::ReconWriter)
    w.state === :writing && return nothing
    w.state === :defining &&
        throw(InvalidStateException("call finalize! before writing data", :defining))
    throw(InvalidStateException("the writer is closed", :closed))
end

# 4.1: tables and objects share one namespace
function claim!(w::ReconWriter, name, what::String)::String
    checkdefining(w)
    s = checkname(name, what)
    s in w.names && throw(ArgumentError("the file already has a table or object called $(repr(s)) (4.1)"))
    push!(w.names, s)
    return s
end

# ---------------------------------------------------------------- declarations

"""
    addtable!(writer::ReconWriter, name; metadata = nothing) -> TableWriter

Declares a table (before [`finalize!`](@ref)). Tables and objects share one namespace (4.1);
names are non-empty strings. `metadata` (`tmeta`) is a dictionary or named tuple with string or
`Symbol` keys, and values that msgpack can hold (checked now).
"""
function addtable! end

"""
    addobject!(writer::ReconWriter, name; metadata = nothing) -> ObjectWriter

Declares an object (before [`finalize!`](@ref)): a map of fields, set with
[`addfields!`](@ref). `metadata` is the object's metadata.
"""
function addobject! end

"""
    addsignal!(table::TableWriter, name; metadata = nothing) -> table

Declares a signal of a table: one value per row. Signals and aliases share one namespace
(CLARIFICATIONS 4.2). `metadata` is the variable's `vmeta` entry. Returns the table, so that
calls can follow one another.
"""
function addsignal!(t::TableWriter, name; metadata = nothing)
    checkdefining(t.file)
    s = checkvariable(t, name)
    v = VariableDecl(s, checkmetadata(metadata, "$(t.name).$s"), nothing, nothing)
    push!(t.signals, v)
    t.names[s] = v
    return t
end

"""
    addalias!(table::TableWriter, name, of; transform = nothing, metadata = nothing) -> table

Declares an alias: a variable whose values are those of the signal `of` (declared before, not
an alias: CLARIFICATIONS 5.2.1), with `transform` applied. No data is stored for it: a meld
gives it its signal's block (5.3.3). `transform` is a string (`"inv"`, `"aff(2,1)"`), a
[`Transform`](@ref), or `nothing`; a string outside the grammar (8.1) throws
[`InvalidTransformError`](@ref), and an empty one is none.
"""
function addalias!(t::TableWriter, name, of; transform = nothing, metadata = nothing)
    checkdefining(t.file)
    s = checkvariable(t, name)
    base = of isa Union{AbstractString,Symbol} ? get(t.names, String(of), nothing) : nothing
    if base === nothing || base.of !== nothing
        throw(ArgumentError("$(t.name).$s: $(repr(of)) is not a signal of the table (5.2.1)"))
    end
    v = VariableDecl(s, checkmetadata(metadata, "$(t.name).$s"), base.name, checktransform(transform))
    push!(t.aliases, v)
    t.names[s] = v
    return t
end

function checkvariable(t::TableWriter, name)::String
    s = checkname(name, "variable")
    haskey(t.names, s) && throw(ArgumentError("table $(t.name) already has a variable $(repr(s)) (4.2)"))
    return s
end

"""
    finalize!(writer::ReconWriter) -> writer

Ends the declarations and writes the header: a wall's as it is, a meld's with placeholders for
the data's places, rewritten by `close`. Data can be written from now on.
"""
function finalize! end

# vmeta: the variables given metadata, signals then aliases
function vmeta(t::TableWriter)::ReconDict
    d = ReconDict()
    for v in Iterators.flatten((t.signals, t.aliases))
        v.metadata === nothing || (d[v.name] = v.metadata)
    end
    return d
end

orempty(m::Union{ReconDict,Nothing}) = m === nothing ? ReconDict() : m

# The 18 leading bytes (1.1)
function writelead(io::IO, ident::String, header::Vector{UInt8})
    length(header) <= typemax(UInt32) || throw(ArgumentError("the header is larger than 4 GiB"))
    write(io, codeunits(ident), hton(UInt32(length(header))), header)
    return nothing
end

# Where a writer writes: a path is opened (and closed by the writer), an IO is used as it is
function destination(dest, mode::String)
    dest isa IO && return dest, false
    dest isa AbstractString || throw(ArgumentError("a writer writes to a path or an IO, not a $(typeof(dest))"))
    return open(dest, mode), true
end

function withwriter(f, w::ReconWriter; kwargs...)
    try
        f(w)
    catch
        # The error that stopped f is the one to report; the file is left as an interrupted
        # writer leaves it
        try
            close(w; allowmissing = true)
        catch
        end
        rethrow()
    end
    close(w; kwargs...)
    return w
end

# ---------------------------------------------------------------- wall

"""
    WallTableWriter <: TableWriter

A table of a [`WallWriter`](@ref). Rows are written with [`addrow!`](@ref) and
[`addrows!`](@ref).
"""
struct WallTableWriter <: TableWriter
    file::Any                      # the WallWriter
    name::String
    metadata::Union{ReconDict,Nothing}
    signals::Vector{VariableDecl}
    aliases::Vector{VariableDecl}
    names::Dict{String,VariableDecl}
end

"""
    WallObjectWriter <: ObjectWriter

An object of a [`WallWriter`](@ref): each [`addfields!`](@ref) is a field entry.
"""
struct WallObjectWriter <: ObjectWriter
    file::Any
    name::String
    metadata::Union{ReconDict,Nothing}
end

"""
    WallWriter(dest; metadata = nothing, flushbytes = 65536) -> WallWriter
    WallWriter(f, dest; kwargs...)

Writes a wall file to `dest`, a path (created or truncated, and closed by `close`) or an `IO`
(left open). A wall is a header followed by entries appended as they come, so it can be read,
and followed with [`refresh!`](@ref), while it is being written. `metadata` is the file's
(`fmeta`).

Entries are collected until `flushbytes` bytes are waiting, then written to `dest` and flushed,
so a reader sees every complete row written up to then; `flush(writer)` does it at any time,
and `flushbytes = 0` after every entry. A row or field entry that is refused leaves nothing
behind (9.3).

With a function first, calls `f(writer)`, then closes it (also if `f` throws), and returns the
writer.

```julia
WallWriter("run.wll"; metadata = Dict("solver" => "dassl")) do w
    t = addtable!(w, "T")
    addsignal!(t, "time"; metadata = Dict("units" => "s"))
    addsignal!(t, "x")
    addalias!(t, "minus_x", "x"; transform = "inv")
    finalize!(w)
    addrow!(t, [0.0, 1.5])
    addrow!(t, (time = 0.1, x = 1.25))
end
```
"""
mutable struct WallWriter <: ReconWriter
    const io::IO
    const own::Bool
    const metadata::Union{ReconDict,Nothing}
    const tables::Vector{WallTableWriter}
    const objects::Vector{WallObjectWriter}
    const names::Set{String}
    const flushbytes::Int
    const pending::IOBuffer
    const scratch::IOBuffer
    state::Symbol    # :defining, :writing, :closed
end

function WallWriter(dest; metadata = nothing, flushbytes::Integer = 65536)
    flushbytes >= 0 || throw(ArgumentError("flushbytes must be non-negative, not $flushbytes"))
    m = checkmetadata(metadata, "the file")
    io, own = destination(dest, "w")
    return WallWriter(io, own, m, WallTableWriter[], WallObjectWriter[], Set{String}(),
        Int(flushbytes), IOBuffer(), IOBuffer(), :defining)
end

WallWriter(f::Function, dest; kwargs...) = withwriter(f, WallWriter(dest; kwargs...))

function addtable!(w::WallWriter, name; metadata = nothing)
    s = claim!(w, name, "table")
    t = WallTableWriter(w, s, checkmetadata(metadata, "table $s"), VariableDecl[], VariableDecl[],
        Dict{String,VariableDecl}())
    push!(w.tables, t)
    return t
end

function addobject!(w::WallWriter, name; metadata = nothing)
    s = claim!(w, name, "object")
    o = WallObjectWriter(w, s, checkmetadata(metadata, "object $s"))
    push!(w.objects, o)
    return o
end

function finalize!(w::WallWriter)
    checkdefining(w)
    tabs = ReconDict()
    for t in w.tables
        als = ReconDict()
        for a in t.aliases
            als[a.name] = a.transform === nothing ? ReconDict("s" => a.of) :
                          ReconDict("s" => a.of, "t" => a.transform)
        end
        # sigs, als, tmeta and vmeta are always written: older readers require them (Appendix A)
        tabs[t.name] = ReconDict("sigs" => String[s.name for s in t.signals], "als" => als,
            "tmeta" => orempty(t.metadata), "vmeta" => vmeta(t))
    end
    objs = ReconDict()
    for o in w.objects
        objs[o.name] = orempty(o.metadata)
    end
    header = MsgPack.encode(ReconDict("fmeta" => orempty(w.metadata), "tabs" => tabs, "objs" => objs))
    writelead(w.io, WALL_ID, header)
    flush(w.io)
    w.state = :writing
    return w
end

# Appends one entry {name: ...}, its value written by body(io)
function entry!(body, w::WallWriter, name::String)
    s = w.scratch
    try
        write(s, 0x81)
        MsgPack.encode(s, name)
        body(s)
    catch
        take!(s)    # nothing of a refused entry is kept
        rethrow()
    end
    b = take!(s)
    length(b) <= typemax(UInt32) || throw(ArgumentError("an entry of $name is larger than 4 GiB"))
    write(w.pending, hton(UInt32(length(b))), b)
    position(w.pending) >= w.flushbytes && send!(w)
    return nothing
end

function send!(w::WallWriter)
    if position(w.pending) > 0
        write(w.io, take!(w.pending))
        flush(w.io)
    end
    return nothing
end

"""
    addrow!(table::WallTableWriter, row) -> table

Appends a row: a value for every signal, in the order they were declared (a vector or tuple),
or by name (a named tuple or a dictionary with string or `Symbol` keys, holding every signal
and nothing else). Values are written as they are: `Float64` as float 64, `Float32` as float
32, integers, `Bool`, strings, `missing` and `nothing` as nil, and vectors and dictionaries as
msgpack arrays and maps (see [`MsgPack.encode`](@ref ReconFormat.MsgPack.encode)).
"""
function addrow!(t::WallTableWriter, row)
    w = t.file::WallWriter
    checkwriting(w)
    values = rowvalues(t, row)
    entry!(w, t.name) do io
        MsgPack.arrayheader(io, length(values), values)
        for x in values
            MsgPack.enc(io, x)
        end
    end
    return t
end

function rowvalues(t::WallTableWriter, row::Union{AbstractVector,Tuple})
    length(row) == length(t.signals) ||
        throw(ArgumentError("a row of $(t.name) needs $(length(t.signals)) values, not $(length(row)) (5.1.2)"))
    return row
end

function rowvalues(t::WallTableWriter, row::Union{AbstractDict,NamedTuple})
    for k in keys(row)
        s = k isa Union{AbstractString,Symbol} ? String(k) : nothing
        v = s === nothing ? nothing : get(t.names, s, nothing)
        (v === nothing || v.of !== nothing) && throw(ArgumentError("$(repr(k)) is not a signal of $(t.name)"))
    end
    length(row) == length(t.signals) || throw(ArgumentError("a row of $(t.name) needs a value for every signal"))
    return Any[byname(t, row, s.name) for s in t.signals]
end

rowvalues(t::WallTableWriter, row) =
    throw(ArgumentError("a row of $(t.name) is a vector, tuple, named tuple or dictionary, not a $(typeof(row))"))

byname(t, row::NamedTuple, s::String) = haskey(row, Symbol(s)) ? row[Symbol(s)] : nobyname(t, s)
function byname(t, row::AbstractDict, s::String)
    haskey(row, s) && return row[s]
    haskey(row, Symbol(s)) && return row[Symbol(s)]
    return nobyname(t, s)
end
nobyname(t, s) = throw(ArgumentError("a row of $(t.name) has no value for $s"))

"""
    addrows!(table::WallTableWriter, rows) -> table

Appends several rows: the rows of a matrix (a column per signal), the rows of a
[Tables.jl](https://github.com/JuliaData/Tables.jl) table (its columns matched to the signals
by name: every signal, and nothing else), or each element of any other iterable, as
[`addrow!`](@ref) takes it. Rows are appended one by one: if one is refused, the rows before it
stay written.
"""
function addrows!(t::WallTableWriter, rows)
    w = t.file::WallWriter
    checkwriting(w)
    if rows isa AbstractMatrix
        size(rows, 2) == length(t.signals) ||
            throw(ArgumentError("a matrix of rows of $(t.name) needs $(length(t.signals)) columns, not $(size(rows, 2))"))
        for i in axes(rows, 1)
            addrow!(t, view(rows, i, :))
        end
    elseif Tables.istable(rows)
        columns = signalcolumns(t, Tables.columns(rows))
        n = isempty(columns) ? 0 : length(columns[1])
        for i in 1:n
            entry!(w, t.name) do io
                MsgPack.arrayheader(io, length(columns), columns)
                for c in columns
                    MsgPack.enc(io, c[firstindex(c)+i-1])
                end
            end
        end
    else
        for row in rows
            addrow!(t, row)
        end
    end
    return t
end

# A Tables.jl table's columns in the order of the table's signals: every signal, nothing else
function signalcolumns(t::TableWriter, cols)::Vector{AbstractVector}
    names = Tables.columnnames(cols)
    for n in names
        v = get(t.names, String(n), nothing)
        (v === nothing || v.of !== nothing) && throw(ArgumentError("column $n is not a signal of $(t.name)"))
    end
    out = AbstractVector[]
    for s in t.signals
        Symbol(s.name) in names || throw(ArgumentError("the rows of $(t.name) have no column $(s.name)"))
        push!(out, Tables.getcolumn(cols, Symbol(s.name)))
    end
    return out
end

"""
    addfields!(object::ObjectWriter, fields) -> object
    addfields!(object::ObjectWriter; fields...) -> object

Sets fields of an object: a dictionary or named tuple with string or `Symbol` keys. A later
value of a field replaces an earlier one, nested maps included (CLARIFICATIONS 5.1.5). A wall
writes each call as a field entry; a meld keeps the fields merged and writes them as the
object's block at `close` (an object never given fields is an empty map).
"""
function addfields! end

addfields!(o::ObjectWriter; fields...) = addfields!(o, NamedTuple(fields))

function addfields!(o::WallObjectWriter, fields)
    w = o.file::WallWriter
    checkwriting(w)
    f = checkfields(fields, "object $(o.name)")
    entry!(io -> MsgPack.encode(io, f), w, o.name)
    return o
end

"""
    flush(writer::WallWriter)

Writes every waiting entry to the file and flushes it, so readers see them.
"""
function Base.flush(w::WallWriter)
    checkwriting(w)
    send!(w)
    return nothing
end

"""
    close(writer::WallWriter)

Finalizes the writer if need be, writes every waiting entry, and closes the file if the writer
opened it. Closing again does nothing.
"""
function Base.close(w::WallWriter; allowmissing::Bool = false)
    w.state === :closed && return nothing
    try
        w.state === :defining && finalize!(w)
        send!(w)
    finally
        w.state = :closed
        w.own ? close(w.io) : flush(w.io)
    end
    return nothing
end

Base.isopen(w::ReconWriter) = w.state !== :closed

# ---------------------------------------------------------------- meld

# 9 bytes that are not an unsigned integer (fixstr "????????"): a reader of an unfinished file
# sees missing data (6.1, 6.4)
const PLACEHOLDER = "????????"

# An offset or length as uint 64, always 9 bytes like the placeholder: no 4 GiB limit (6.1)
struct UInt64Field
    x::UInt64
end

MsgPack.enc(io::IO, x::UInt64Field) = (write(io, 0xcf, hton(x.x)); nothing)

# Where a block is: offset and length in the file, and whether it is shuffled (7.7)
struct Location
    offset::Int64
    length::Int64
    shuffled::Bool
end

"""
    MeldTableWriter <: TableWriter

A table of a [`MeldWriter`](@ref). Columns are written with [`writecolumn!`](@ref).
"""
mutable struct MeldTableWriter <: TableWriter
    const file::Any                  # the MeldWriter
    const name::String
    const metadata::Union{ReconDict,Nothing}
    const signals::Vector{VariableDecl}
    const aliases::Vector{VariableDecl}
    const names::Dict{String,VariableDecl}
    const written::Dict{String,Location}
    rows::Int                        # -1 until a column is written
end

"""
    MeldObjectWriter <: ObjectWriter

An object of a [`MeldWriter`](@ref): [`addfields!`](@ref) sets its fields, written as its
block at `close`.
"""
mutable struct MeldObjectWriter <: ObjectWriter
    const file::Any
    const name::String
    const metadata::Union{ReconDict,Nothing}
    const fields::ReconDict
    location::Union{Location,Nothing}
end

"""
    MeldWriter(dest; metadata = nothing, compress = :none, shuffle = compress !== :none) -> MeldWriter
    MeldWriter(f, dest; kwargs...)

Writes a meld file to `dest`, a path (created or truncated, and closed by `close`) or a
seekable `IO` (left open, positioned at the end of the file after `close`). `metadata` is the
file's (`fmeta`).

[`finalize!`](@ref) writes the header with a 9-byte placeholder for every offset and length.
Each column is written as soon as [`writecolumn!`](@ref) is called, so the data is never all
held in memory, and `close` rewrites the header in place with the real places as 9-byte
unsigned integers, so a file may pass 4 GiB (CLARIFICATIONS 6.1). A file left unclosed reads
as missing data (6.4).

`compress = :gzip` stores every block as an independent gzip member (`comp: "gzip"`, 7.1, with
CodecZlib.jl at level 6); `:none` (the default) leaves them uncompressed (`comp: false`). bzip2
is read but not written. `shuffle` stores each non-empty column whose values are all `Float64`
(or all `Float32`) with the shuffle filter (`"f": "shuffle"`, 7.7), which compresses better:
on by default when compressing, and only allowed then. The header is reserved as if every
variable had the filter; `close` drops it from the columns that are not shuffled, writes the
shorter header's length and pads it with zeros (6.2, 6.3).

With a function first, calls `f(writer)`, then closes it (also if `f` throws, then allowing
missing data), and returns the writer.

```julia
MeldWriter("run.mld"; compress = :gzip) do w
    t = addtable!(w, "T")
    addsignal!(t, "time")
    addsignal!(t, "x")
    addalias!(t, "minus_x", "x"; transform = "inv")
    finalize!(w)
    writecolumn!(t, "time", [0.0, 0.1])
    writecolumn!(t, "x", [1.5, 1.25])
end
```
"""
mutable struct MeldWriter <: ReconWriter
    const io::IO
    const own::Bool
    const metadata::Union{ReconDict,Nothing}
    const tables::Vector{MeldTableWriter}
    const objects::Vector{MeldObjectWriter}
    const names::Set{String}
    const compress::Symbol
    const shuffle::Bool
    headerlength::Int
    state::Symbol
end

function MeldWriter(dest; metadata = nothing, compress::Symbol = :none, shuffle::Bool = compress !== :none)
    compress in (:none, :gzip) ||
        throw(ArgumentError("cannot compress with $(repr(compress)): :gzip or :none (bzip2 is read but not written)"))
    shuffle && compress === :none && throw(ArgumentError("the shuffle filter needs compression (7.7)"))
    m = checkmetadata(metadata, "the file")
    io, own = destination(dest, "w+")
    return MeldWriter(io, own, m, MeldTableWriter[], MeldObjectWriter[], Set{String}(), compress,
        shuffle, 0, :defining)
end

MeldWriter(f::Function, dest; kwargs...) = withwriter(f, MeldWriter(dest; kwargs...))

function addtable!(w::MeldWriter, name; metadata = nothing)
    s = claim!(w, name, "table")
    t = MeldTableWriter(w, s, checkmetadata(metadata, "table $s"), VariableDecl[], VariableDecl[],
        Dict{String,VariableDecl}(), Dict{String,Location}(), -1)
    push!(w.tables, t)
    return t
end

function addobject!(w::MeldWriter, name; metadata = nothing)
    s = claim!(w, name, "object")
    o = MeldObjectWriter(w, s, checkmetadata(metadata, "object $s"), ReconDict(), nothing)
    push!(w.objects, o)
    return o
end

function finalize!(w::MeldWriter)
    checkdefining(w)
    header = meldheader(w, true)
    w.headerlength = length(header)
    writelead(w.io, MELD_ID, header)
    w.state = :writing
    return w
end

# Where an offset or a length goes: the value, or a placeholder until it is known
place(x::Union{Location,Nothing}, f::Symbol) = x === nothing ? PLACEHOLDER : UInt64Field(getfield(x, f))

# The header; reserve: as finalize! writes it, with the filter on every variable that may get one
function meldheader(w::MeldWriter, reserve::Bool)::Vector{UInt8}
    tabs = ReconDict()
    for t in w.tables
        all = vcat(t.signals, t.aliases)
        toff = ReconDict()
        for v in all
            loc = get(t.written, something(v.of, v.name), nothing)
            e = ReconDict("i" => place(loc, :offset), "l" => place(loc, :length))
            v.transform === nothing || (e["t"] = v.transform)
            # An alias carries its signal's filter (7.7)
            if reserve ? w.shuffle : (loc !== nothing && loc.shuffled)
                e["f"] = "shuffle"
            end
            toff[v.name] = e
        end
        tabs[t.name] = ReconDict("vars" => String[v.name for v in all], "toff" => toff,
            "tmeta" => orempty(t.metadata), "vmeta" => vmeta(t))
    end
    objs = ReconDict()
    for o in w.objects
        objs[o.name] = ReconDict("i" => place(o.location, :offset), "l" => place(o.location, :length),
            "ometa" => orempty(o.metadata))
    end
    # fmeta, tmeta, vmeta and comp are always written: older readers require them (Appendix A)
    return MsgPack.encode(ReconDict("fmeta" => orempty(w.metadata), "tabs" => tabs, "objs" => objs,
        "comp" => w.compress === :gzip ? "gzip" : false))
end

# Appends a block at the writer's position, compressed if the file is
function writeblock!(w::MeldWriter, raw::Vector{UInt8}, shuffled::Bool)::Location
    bytes = w.compress === :gzip ? gzip_member(raw) : raw
    offset = Int64(position(w.io))
    write(w.io, bytes)
    return Location(offset, length(bytes), shuffled)
end

# A column's values as one float type, if they all have it: (vector, true), else (values, false)
floatcolumn(x::AbstractVector{<:Union{Float64,Float32}}) = x, !isempty(x)
function floatcolumn(x::AbstractVector)
    isempty(x) && return x, false
    all(v -> v isa Float64, x) && return Float64[v for v in x], true
    all(v -> v isa Float32, x) && return Float32[v for v in x], true
    return x, false
end

"""
    writecolumn!(table::MeldTableWriter, signal, values::AbstractVector) -> table

Writes a signal's values, first row first, once. Every signal of a table has the same number of
values (CLARIFICATIONS 5.3.4); a column of one value is still an array. Values are written as
[`addrow!`](@ref) writes them: `Float64` as float 64, `Float32` as float 32, integers, `Bool`,
strings, `missing` and `nothing` as nil, vectors and dictionaries as arrays and maps. The
signal's aliases share its block (5.3.3).
"""
function writecolumn!(t::MeldTableWriter, signal, values::AbstractVector)
    w = t.file::MeldWriter
    checkwriting(w)
    s = signal isa Union{AbstractString,Symbol} ? String(signal) : nothing
    v = s === nothing ? nothing : get(t.names, s, nothing)
    (v === nothing || v.of !== nothing) && throw(ArgumentError("$(repr(signal)) is not a signal of $(t.name)"))
    haskey(t.written, s) && throw(ArgumentError("$(t.name).$s has been written already"))
    n = length(values)
    if t.rows >= 0 && n != t.rows
        throw(ArgumentError("$(t.name).$s has $n values, the table's other signals $(t.rows) (5.3.4)"))
    end
    floats, isfloat = w.shuffle ? floatcolumn(values) : (values, false)
    raw = isfloat ? shuffle_column(floats) : MsgPack.encode(values)
    t.written[s] = writeblock!(w, raw, isfloat)
    t.rows = n
    return t
end

function addfields!(o::MeldObjectWriter, fields)
    w = o.file::MeldWriter
    checkwriting(w)
    for (k, v) in checkfields(fields, "object $(o.name)")
        o.fields[k] = v
    end
    return o
end

"""
    close(writer::MeldWriter; allowmissing = false)

Finalizes the writer if need be, writes the objects' blocks, rewrites the header with every
block's place, and closes the file if the writer opened it. Closing again does nothing.

A signal never written is refused (an `InvalidStateException`) unless `allowmissing = true`:
the file is then left as an interrupted writer leaves it, with no place for that data, which
readers report as missing (6.4). Either way the file is closed.
"""
function Base.close(w::MeldWriter; allowmissing::Bool = false)
    w.state === :closed && return nothing
    try
        w.state === :defining && finalize!(w)
        w.state = :closed
        unwritten = String["$(t.name).$(s.name)" for t in w.tables for s in t.signals if !haskey(t.written, s.name)]
        if !isempty(unwritten) && !allowmissing
            more = length(unwritten) > 5 ? ", ..." : ""
            throw(InvalidStateException("never written: $(join(first(unwritten, 5), ", "))$more " *
                                        "(close with allowmissing = true to leave it missing)", :closed))
        end
        for o in w.objects
            o.location = writeblock!(w, MsgPack.encode(o.fields), false)
        end
        header = meldheader(w, false)
        n = length(header)
        n > w.headerlength && error("internal: the rewritten header grew")
        stop = position(w.io)
        seek(w.io, 14)
        write(w.io, hton(UInt32(n)), header)
        # The bytes the shorter header leaves before the data are zeros (6.2, 6.3)
        write(w.io, zeros(UInt8, w.headerlength - n))
        seek(w.io, stop)
    finally
        w.state = :closed
        w.own ? close(w.io) : flush(w.io)
    end
    return nothing
end
