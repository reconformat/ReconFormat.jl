# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# What the meld and wall readers share

"""
    ReconFile

An open recon file: a [`MeldReader`](@ref) or a [`Wall`](@ref). Each has the fields `format`
(`:meld` or `:wall`) and `metadata` (the file metadata, `fmeta`, a [`ReconDict`](@ref)), and
works with [`tablenames`](@ref), [`objectnames`](@ref), [`table`](@ref), [`object`](@ref),
[`tableof`](@ref) and `close`.
"""
abstract type ReconFile end

"""
    ReconTable

A table of a recon file: a [`MeldTable`](@ref) or a [`WallTable`](@ref). Each has the fields
`name`, `metadata` (`tmeta`) and `variables` (every variable's name, signals and aliases
alike), and works with [`hasvariable`](@ref), [`variablemetadata`](@ref),
[`transformof`](@ref), [`isavailable`](@ref), [`readcolumn`](@ref) (also `table[variable]`),
[`readcolumns`](@ref) and [`rowcount`](@ref).

Every table is a [Tables.jl](https://github.com/JuliaData/Tables.jl) column source, so
`DataFrame(table)` gives a data frame of its variables (those whose data is available, see
[`isavailable`](@ref)), in order, transformed. A table whose columns differ in length cannot be
one: [`ReconFormatError`](@ref) of kind `:column`.
"""
abstract type ReconTable end

"""
    ReconObject

An object of a recon file: a [`MeldObject`](@ref) or a [`WallObject`](@ref). Each has the
fields `name` and `metadata`, and works with [`fields`](@ref) and [`isavailable`](@ref).
"""
abstract type ReconObject end

const MELD_ID = "recon:meld:v01"
const WALL_ID = "recon:wall:v01"

# 3.3: absent, nil and {} are the same; any other value that is not a map is ignored too
asmap(x) = x isa ReconDict ? x : ReconDict()
hget(d::ReconDict, k::String) = get(d, k, nothing)

# The names of a header map that are strings (2.1.1), in file order
stringkeys(d::ReconDict) = String[k for k in keys(d) if k isa String]

# Reads the identifier and the header: (header, the offset just after it)
function readheader(src::ByteSource, ident::String, headerread::Integer)
    first = read(src, 0, max(Int(headerread), 18))
    if length(first) < 14 || view(first, 1:14) != codeunits(ident)
        found = repr(String(first[1:min(14, end)]))
        throw_format(:identifier, "not a $(ident[7:10]) file: it starts $found, not \"$ident\" (1.1.4)")
    end
    length(first) < 18 && throw_format(:truncated, "the file ends inside its header length")
    hlen = Int64(first[15]) << 24 | Int64(first[16]) << 16 | Int64(first[17]) << 8 | Int64(first[18])
    stop = 18 + hlen
    bytes = if stop <= length(first)
        view(first, 19:stop)
    else
        b = read(src, 18, hlen)
        length(b) < hlen && throw_format(:truncated, "the header runs past the end of the file")
        b
    end
    header = MsgPack.decode(bytes)
    header isa ReconDict || throw_format(:header, "the header is not a msgpack map")
    return header, stop
end

function opensource(x; kwargs...)
    x isa ByteSource && return x, false
    return bytesource(x; kwargs...), true
end

# A transform as stored: a string with something besides spaces, else nothing (an empty
# string is no transform, 8.1.4); a value that is not a string is kept, to be reported
function stored_transform(t)
    t === nothing && return nothing
    t isa String && return isempty(replace(t, " " => "")) ? nothing : t
    return t
end

# The transform to apply, or nothing; an invalid one is reported once and read as none (8.3)
function parsed_transform(t, where::String, warned::Set{String}, lk::ReentrantLock)
    t === nothing && return nothing
    try
        t isa String || throw(InvalidTransformError(repr(t)))
        return parse_transform(t)
    catch e
        e isa InvalidTransformError || rethrow()
        first = lock(() -> where in warned ? false : (push!(warned, where); true), lk)
        first && @warn "$where: $(sprint(showerror, e)); reading it untransformed (8.3)"
        return nothing
    end
end

# A column as the caller gets it: transformed, and the caller's own
function present(t::Union{Transform,Nothing}, column::AbstractVector)
    out = apply_transform(t, column)
    return out === column ? copy(column) : out
end

"""
    variablemetadata(table::ReconTable, variable::AbstractString) -> ReconDict

A variable's metadata: its entry in the table's `vmeta` (an empty map if it has none).
"""
function variablemetadata end

"""
    transformof(table::ReconTable, variable::AbstractString) -> Union{String,Nothing}

A variable's transform string as stored (`t`), or `nothing` if it has none (an empty string is
none, CLARIFICATIONS 8.1.4). A wall signal has none; a meld does not record which variables are
aliases, so any variable may have one. The values [`readcolumn`](@ref) returns have it applied.
"""
function transformof end

"""
    isavailable(table::ReconTable, variable::AbstractString) -> Bool
    isavailable(object::ReconObject) -> Bool

Whether the data can be read: false for a meld variable or object whose `i` or `l` is not an
unsigned integer (an interrupted writer, CLARIFICATIONS 6.4), and for a wall alias of a name
that is not a signal of its table (5.2.1). Reading such data throws [`MissingDataError`](@ref).
Data that is available may still be refused for its codec or filter
([`UnsupportedCodecError`](@ref), [`UnsupportedFilterError`](@ref)).
"""
function isavailable end

"""
    readcolumn(table::ReconTable, variable::AbstractString) -> AbstractVector

A variable's values, first row first, with its transform applied (CLARIFICATIONS 8), as a
vector the caller owns. Its type follows the values, as
[`MsgPack.unpack_column`](@ref ReconFormat.MsgPack.unpack_column) gives it: `Vector{Float64}`,
`Vector{Float32}`, `Vector{Int64}` (or `Int128` when `inv` must), `Vector{UInt64}`,
`Vector{Bool}`, or `Vector{Any}` for anything else and for no values. `table[variable]` is the
same.

An invalid transform is reported once (a warning) and the values are returned untransformed
(8.3). Throws [`MissingDataError`](@ref), [`UnsupportedCodecError`](@ref),
[`UnsupportedFilterError`](@ref), or [`ReconFormatError`](@ref) for damaged data.
"""
function readcolumn end

"""
    readcolumns(table::ReconTable, variables = table.variables) -> Vector{AbstractVector}

Several variables' values, in the order asked, as [`readcolumn`](@ref) gives each. A meld
reads blocks that lie close together (gaps up to 16 KiB) in one read, so a table's columns
cost one request over HTTP rather than one each.
"""
function readcolumns end

"""
    rowcount(table::ReconTable) -> Int

The number of rows: a wall's complete rows read so far, or the length of a meld table's first
available column (0 if none is).
"""
function rowcount end

"""
    hasvariable(table::ReconTable, variable::AbstractString) -> Bool

Whether the table has a variable (a signal or an alias) of this name.
"""
hasvariable(t::ReconTable, v::AbstractString) = haskey(t.index, v)

Base.getindex(t::ReconTable, v::AbstractString) = readcolumn(t, v)

"""
    fields(object::ReconObject) -> ReconDict

An object's fields, a map the caller owns: a meld object's block decoded (CLARIFICATIONS 5.4),
or a wall object's field entries applied in order so far (5.1.5). Throws
[`MissingDataError`](@ref) for a meld object the header does not locate (6.4).
"""
function fields end

"""
    tablenames(file::ReconFile) -> Vector{String}

The tables' names, in header order.
"""
tablenames(r::ReconFile) = String[t.name for t in r.tables]

"""
    objectnames(file::ReconFile) -> Vector{String}

The objects' names, in header order.
"""
objectnames(r::ReconFile) = String[o.name for o in r.objects]

"""
    table(file::ReconFile, name::AbstractString) -> ReconTable

The table of this name; a `KeyError` if there is none.
"""
function table(r::ReconFile, name::AbstractString)
    for t in r.tables
        t.name == name && return t
    end
    throw(KeyError(name))
end

"""
    object(file::ReconFile, name::AbstractString) -> ReconObject

The object of this name; a `KeyError` if there is none.
"""
function object(r::ReconFile, name::AbstractString)
    for o in r.objects
        o.name == name && return o
    end
    throw(KeyError(name))
end

"""
    tableof(file::ReconFile, variable::AbstractString) -> Union{ReconTable,Nothing}

The first table that has this variable, or `nothing`.
"""
function tableof(r::ReconFile, v::AbstractString)
    for t in r.tables
        hasvariable(t, v) && return t
    end
    return nothing
end

Base.close(r::ReconFile) = (r.own && close(r.source); nothing)

function Base.show(io::IO, t::ReconTable)
    print(io, nameof(typeof(t)), "(")
    show(io, t.name)
    print(io, ", ", length(t.variables), " variables)")
end

function Base.show(io::IO, o::ReconObject)
    print(io, nameof(typeof(o)), "(")
    show(io, o.name)
    print(io, ")")
end
