# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Reading wall files: a header, then entries appended as a simulation runs (CLARIFICATIONS 1.2,
# 5.1, 5.2, 9). A wall is read in one pass, each signal's values gathered into a typed column.

const K_EMPTY = 0x00
const K_F64 = 0x01
const K_F32 = 0x02
const K_I64 = 0x03
const K_BOOL = 0x04
const K_ANY = 0x05

# One signal's values as they arrive: a typed vector while every value has one type, then
# values of any type
mutable struct ColumnBuilder
    kind::UInt8
    f64::Vector{Float64}
    f32::Vector{Float32}
    i64::Vector{Int64}
    bools::Vector{Bool}
    anys::Vector{Any}
end

ColumnBuilder() = ColumnBuilder(K_EMPTY, Float64[], Float32[], Int64[], Bool[], Any[])

function typed(c::ColumnBuilder)::AbstractVector
    k = c.kind
    return k == K_F64 ? c.f64 : k == K_F32 ? c.f32 : k == K_I64 ? c.i64 : k == K_BOOL ? c.bools : c.anys
end

function toany!(c::ColumnBuilder)
    if c.kind != K_ANY
        c.anys = Vector{Any}(typed(c))
        c.kind = K_ANY
        c.f64, c.f32, c.i64, c.bools = Float64[], Float32[], Int64[], Bool[]
    end
    return c
end

# Pushes x onto the typed vector v of kind k, or onto the values once the types differ
macro pushtyped(c, k, field, x)
    quote
        local c = $(esc(c))
        if c.kind == $k
            push!(c.$field, $(esc(x)))
        elseif c.kind == K_EMPTY
            c.kind = $k
            push!(c.$field, $(esc(x)))
        else
            push!(toany!(c).anys, $(esc(x)))
        end
    end
end

pushvalue!(c::ColumnBuilder, x::Float64) = @pushtyped(c, K_F64, f64, x)
pushvalue!(c::ColumnBuilder, x::Float32) = @pushtyped(c, K_F32, f32, x)
pushvalue!(c::ColumnBuilder, x::Int64) = @pushtyped(c, K_I64, i64, x)
pushvalue!(c::ColumnBuilder, x::Bool) = @pushtyped(c, K_BOOL, bools, x)
pushvalue!(c::ColumnBuilder, x) = push!(toany!(c).anys, x)

# The column so far, as unpack_column would type it (not copied: present copies)
function snapshot(c::ColumnBuilder)::AbstractVector
    c.kind == K_EMPTY && return Any[]
    c.kind == K_ANY && return MsgPack.narrow(c.anys)
    return typed(c)
end

# A variable of a wall table: a signal (its position in sigs) or an alias (base and transform)
struct WallVariable
    index::Int                     # position in sigs, 0 for an alias
    base::Union{String,Nothing}    # an alias's base name, if a string
    t::Any                         # an alias's transform as stored
end

"""
    WallTable <: ReconTable

A table of a wall file: its data is in memory, read when the file was (and by
[`refresh!`](@ref)). Fields: `name`, `metadata` (`tmeta`), `signals` (`sigs` order),
`aliases`, `variables` (the signals, then the aliases). See [`ReconTable`](@ref) for what it
does, and [`aliasof`](@ref).
"""
mutable struct WallTable <: ReconTable
    const name::String
    const metadata::ReconDict
    const signals::Vector{String}
    const aliases::Vector{String}
    const variables::Vector{String}
    const index::Dict{String,WallVariable}
    const vmeta::ReconDict
    const builders::Vector{ColumnBuilder}   # one per position in sigs, named or not
    const key::Vector{UInt8}                # the name's bytes, to match entries
    const warned::Set{String}
    const lock::ReentrantLock               # the wall's
    rows::Int
end

function WallTable(name::String, tab::ReconDict, lk::ReentrantLock)
    sigs = hget(tab, "sigs")
    positions = sigs isa Vector{Any} ? sigs : Any[]
    index = Dict{String,WallVariable}()
    signals = String[]
    for (k, s) in enumerate(positions)
        # 4.2: names are unique; the first wins. A name that is not a string keeps its position.
        if s isa String && !haskey(index, s)
            index[s] = WallVariable(k, nothing, nothing)
            push!(signals, s)
        end
    end
    aliases = String[]
    als = asmap(hget(tab, "als"))
    for a in stringkeys(als)
        haskey(index, a) && continue
        spec = asmap(als[a])
        s = hget(spec, "s")
        index[a] = WallVariable(0, s isa String ? s : nothing, hget(spec, "t"))
        push!(aliases, a)
    end
    builders = ColumnBuilder[ColumnBuilder() for _ in positions]
    return WallTable(name, asmap(hget(tab, "tmeta")), signals, aliases, vcat(signals, aliases),
        index, asmap(hget(tab, "vmeta")), builders, Vector{UInt8}(codeunits(name)), Set{String}(), lk, 0)
end

"""
    WallObject <: ReconObject

An object of a wall file. Fields: `name`, `metadata` (its entry in `objs`). [`fields`](@ref)
gives its field entries applied in order so far (CLARIFICATIONS 5.1.5).
"""
struct WallObject <: ReconObject
    name::String
    metadata::ReconDict
    current::ReconDict
    lock::ReentrantLock
end

"""
    Wall <: ReconFile

A wall file read by [`openwall`](@ref) (or [`openrecon`](@ref)). Fields:

- `format`: `:wall`;
- `metadata`: the file metadata (`fmeta`);
- `tables`, `objects`: vectors of [`WallTable`](@ref) and [`WallObject`](@ref), in header
  order (an object with a table's name is left out: tables and objects share one namespace,
  4.1).

See [`ReconFile`](@ref) for what it does, and [`istruncated`](@ref), [`iscorrupt`](@ref),
[`refresh!`](@ref). `close` closes a source the wall opened (from a path or URL).
"""
mutable struct Wall <: ReconFile
    const format::Symbol
    const metadata::ReconDict
    const tables::Vector{WallTable}
    const objects::Vector{WallObject}
    const source::ByteSource
    const own::Bool
    const lock::ReentrantLock
    position::Int64       # where the next entry starts
    truncated::Bool
    corrupt::Bool
end

"""
    openwall(source; kwargs...) -> Wall
    openwall(f, source; kwargs...)

Reads a wall file in one pass. `source` is a path, a URL (read as a whole, one `GET` over a
server that ignores `Range`), bytes, a seekable `IO`, or a [`ByteSource`](@ref); keyword
arguments go to [`bytesource`](@ref). The source stays open for [`refresh!`](@ref) until the
wall is closed. With a function first, calls `f(wall)`, closes it, and returns `f`'s result.

An incomplete last entry, as a writer still running or interrupted leaves, is not an error:
reading stops after the last complete entry and [`istruncated`](@ref) is true
(CLARIFICATIONS 9.1). A complete entry that cannot be decoded, or has the wrong shape (a row of
the wrong length, field entries that are not a map), stops reading there with a warning:
[`iscorrupt`](@ref) is true and every row before it is kept (9.2). No partial row is ever kept
(9.3).

Throws [`ReconFormatError`](@ref) if this is not a wall file (kind `:identifier`) or its header
is damaged.
"""
function openwall(x; kwargs...)
    src, own = opensource(x; kwargs...)
    try
        return Wall(src, own)
    catch
        own && close(src)
        rethrow()
    end
end

openwall(f::Function, x; kwargs...) = withreader(f, openwall(x; kwargs...))

function Wall(src::ByteSource, own::Bool)
    bytes = read(src, 0, typemax(Int64))
    header, stop = readheader(BytesSource(bytes), WALL_ID, length(bytes))
    lk = ReentrantLock()
    tabs = asmap(hget(header, "tabs"))
    tables = WallTable[WallTable(n, asmap(tabs[n]), lk) for n in stringkeys(tabs)]
    names = Set(t.name for t in tables)
    objs = asmap(hget(header, "objs"))
    objects = WallObject[WallObject(n, asmap(objs[n]), ReconDict(), lk)
                         for n in stringkeys(objs) if !(n in names)]
    w = Wall(:wall, asmap(hget(header, "fmeta")), tables, objects, src, own, lk, stop, false, false)
    parse!(w, bytes, Int(stop) + 1, Int64(0))
    return w
end

"""
    istruncated(wall::Wall) -> Bool

Whether the file, as last read, ends in an incomplete entry (CLARIFICATIONS 9.1): the rows
before it are all there. A file still being written usually is; [`refresh!`](@ref) reads on.
"""
istruncated(w::Wall) = w.truncated

"""
    iscorrupt(wall::Wall) -> Bool

Whether reading stopped at a complete entry that could not be decoded (CLARIFICATIONS 9.2).
The rows before it are kept; [`refresh!`](@ref) reads no further.
"""
iscorrupt(w::Wall) = w.corrupt

"""
    refresh!(wall::Wall) -> Int

Reads the entries written since the file was last read, as when following a simulation that is
still running, and returns the number of rows added over all tables. A wall that stopped at an
entry it could not decode ([`iscorrupt`](@ref)) is not read further.
"""
function refresh!(w::Wall)
    lock(w.lock) do
        w.corrupt && return 0
        before = sum((t.rows for t in w.tables); init = 0)
        bytes = read(w.source, w.position, typemax(Int64) - w.position)
        parse!(w, bytes, 1, w.position)
        return sum((t.rows for t in w.tables); init = 0) - before
    end
end

function Base.show(io::IO, w::Wall)
    print(io, "Wall(", length(w.tables), " tables, ", length(w.objects), " objects")
    w.truncated && print(io, ", truncated")
    w.corrupt && print(io, ", corrupt")
    print(io, ")")
end

# The entries of bytes from p on, up to the last complete one. bytes[1] is the file's byte
# base (0-based); w.position becomes the offset where reading stopped.
function parse!(w::Wall, bytes::Vector{UInt8}, p::Int, base::Int64)
    n = length(bytes)
    lock(w.lock) do
        w.truncated = false
        while p <= n
            if n - p + 1 < 4
                w.truncated = true
                break
            end
            len = Int(MsgPack.load(UInt32, bytes, p))
            if len > n - p + 1 - 4
                w.truncated = true
                break
            end
            ok, why = try
                entry!(w, bytes, p + 4, p + 3 + len)
            catch e
                e isa ReconFormatError || rethrow()
                false, e.msg
            end
            if !ok
                w.corrupt = true
                @warn "the wall entry at byte $(base + p - 1) cannot be read ($why): reading stops there (9.2)"
                break
            end
            p += 4 + len
        end
        w.position = base + p - 1
    end
    return nothing
end

# A string key at b[p] within e: (start, length) of its bytes, or nothing
function strkey(b::Vector{UInt8}, p::Int, e::Int)
    p > e && return nothing
    c = b[p]
    if 0xa0 <= c <= 0xbf
        s, len = p + 1, Int(c & 0x1f)
    elseif c == 0xd9 && p + 1 <= e
        s, len = p + 2, Int(b[p+1])
    elseif c == 0xda && p + 2 <= e
        s, len = p + 3, Int(MsgPack.load(UInt16, b, p + 1))
    elseif c == 0xdb && p + 4 <= e
        s, len = p + 5, Int(MsgPack.load(UInt32, b, p + 1))
    else
        return nothing
    end
    s + len - 1 > e && return nothing
    return s, len
end

function findtable(w::Wall, b::Vector{UInt8}, s::Int, len::Int)
    for t in w.tables
        k = t.key
        length(k) == len || continue
        same = true
        @inbounds for i in 1:len
            if k[i] != b[s+i-1]
                same = false
                break
            end
        end
        same && return t
    end
    return nothing
end

# One entry, the bytes b[s:e]: (true, "") if read, (false, why) if it cannot be. Nothing is
# added from an entry that cannot be read.
function entry!(w::Wall, b::Vector{UInt8}, s::Int, e::Int)::Tuple{Bool,String}
    # The usual entry, {"table": [values...]}, is read without decoding it as a whole
    if s <= e && b[s] == 0x81
        key = strkey(b, s + 1, e)
        t = key === nothing ? nothing : findtable(w, b, key[1], key[2])
        if key !== nothing && t !== nothing
            p = key[1] + key[2]
            p > e && return false, "a row of $(t.name) with no values"
            c = b[p]
            m, p = if 0x90 <= c <= 0x9f
                Int(c & 0x0f), p + 1
            elseif c == 0xdc && p + 2 <= e
                Int(MsgPack.load(UInt16, b, p + 1)), p + 3
            elseif c == 0xdd && p + 4 <= e
                Int(MsgPack.load(UInt32, b, p + 1)), p + 5
            else
                return false, "a row of $(t.name) that is not an array (5.1.2)"
            end
            m == length(t.builders) ||
                return false, "a row of $(t.name) with $m values for $(length(t.builders)) signals (5.1.2)"
            # Every value is checked before any is added (9.3)
            q = p
            for _ in 1:m
                q = MsgPack.skipvalue(b, q)
                q > e + 1 && return false, "the entry's values run past its end"
            end
            q == e + 1 || return false, "bytes follow the entry's map"
            for k in 1:m
                p = pushnext!(t.builders[k], b, p, e)
            end
            t.rows += 1
            return true, ""
        end
    end
    return slowentry!(w, MsgPack.decode(view(b, s:e)))
end

# Reads the value at b[p] (checked already) onto c; returns the position after it
@inline function pushnext!(c::ColumnBuilder, b::Vector{UInt8}, p::Int, e::Int)::Int
    m = @inbounds b[p]
    if m == 0xcb
        pushvalue!(c, reinterpret(Float64, MsgPack.load(UInt64, b, p + 1)))
        return p + 9
    elseif m == 0xca
        pushvalue!(c, reinterpret(Float32, MsgPack.load(UInt32, b, p + 1)))
        return p + 5
    elseif m <= 0x7f
        pushvalue!(c, Int64(m))
        return p + 1
    elseif m >= 0xe0
        pushvalue!(c, Int64(reinterpret(Int8, m)))
        return p + 1
    elseif m == 0xd3
        pushvalue!(c, MsgPack.load(Int64, b, p + 1))
        return p + 9
    elseif m == 0xc2 || m == 0xc3
        pushvalue!(c, m == 0xc3)
        return p + 1
    end
    x, p = MsgPack.item(b, p, e)
    pushvalue!(c, x)
    return p
end

# Any other entry, decoded: several keys are read in turn (5.1.1 says one), names neither a
# table nor an object are skipped (5.1.4)
function slowentry!(w::Wall, entry)::Tuple{Bool,String}
    entry isa ReconDict || return false, "an entry that is not a map (5.1.1)"
    rows = Tuple{WallTable,Vector{Any}}[]
    updates = Tuple{WallObject,ReconDict}[]
    for (k, v) in entry
        k isa String || continue
        t = findfirst(t -> t.name == k, w.tables)
        if t !== nothing
            table = w.tables[t]
            if !(v isa Vector{Any}) || length(v) != length(table.builders)
                return false, "a row of $k that is not an array of $(length(table.builders)) values (5.1.2)"
            end
            push!(rows, (table, v))
            continue
        end
        o = findfirst(o -> o.name == k, w.objects)
        if o !== nothing
            v isa ReconDict || return false, "a field entry of $k that is not a map (5.1.3)"
            push!(updates, (w.objects[o], v))
        end
    end
    for (table, row) in rows
        for (k, x) in enumerate(row)
            pushvalue!(table.builders[k], x)
        end
        table.rows += 1
    end
    for (object, value) in updates
        # 5.1.5: field by field, a later value replacing an earlier one, nil included
        for (k, x) in value
            object.current[k] = x
        end
    end
    return true, ""
end

entry(t::WallTable, v::AbstractString) = (x = get(t.index, v, nothing); x === nothing ? throw(KeyError(v)) : x)

variablemetadata(t::WallTable, v::AbstractString) = (entry(t, v); asmap(hget(t.vmeta, String(v))))

function transformof(t::WallTable, v::AbstractString)
    s = stored_transform(entry(t, v).t)
    return s isa String ? s : nothing
end

"""
    aliasof(table::WallTable, variable::AbstractString) -> Union{String,Nothing}

An alias's base signal (its `s`), or `nothing` for a signal (or an alias whose `s` is not a
string).
"""
aliasof(t::WallTable, v::AbstractString) = entry(t, v).base

# The sigs position a variable's values come from, or nothing (an alias of no signal, 5.2.1)
function sigindex(t::WallTable, x::WallVariable)
    x.index > 0 && return x.index
    x.base === nothing && return nothing
    base = get(t.index, x.base, nothing)
    return base === nothing || base.index == 0 ? nothing : base.index
end

isavailable(t::WallTable, v::AbstractString) = sigindex(t, entry(t, v)) !== nothing

function readcolumn(t::WallTable, v::AbstractString)
    x = entry(t, v)
    k = sigindex(t, x)
    k === nothing &&
        throw(MissingDataError("$(t.name).$v is an alias of $(repr(x.base)), which is not a signal of the table (5.2.1)"))
    transform = parsed_transform(stored_transform(x.t), "$(t.name).$v", t.warned, t.lock)
    return lock(() -> present(transform, snapshot(t.builders[k])), t.lock)
end

readcolumns(t::WallTable, vs::AbstractVector{<:AbstractString} = t.variables) =
    AbstractVector[readcolumn(t, v) for v in vs]

rowcount(t::WallTable) = lock(() -> t.rows, t.lock)

fields(o::WallObject) = lock(() -> deepcopy(o.current), o.lock)

isavailable(::WallObject) = true

# A signal's values as stored, for wall2meld: not narrowed, so an integer stays an integer in a
# column of floats, and float 32 stays float 32 (a copy)
function storedcolumn(t::WallTable, s::AbstractString)::AbstractVector
    k = entry(t, s).index
    k > 0 || throw(ArgumentError("$(t.name).$s is not a signal"))
    return lock(() -> copy(typed(t.builders[k])), t.lock)
end
