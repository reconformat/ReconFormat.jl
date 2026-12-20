# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Reading meld files: a header locating every column's block, read lazily (CLARIFICATIONS 1.3,
# 5.3, 5.4, 6, 7)

const DEFAULT_CACHE_BYTES = 64 * 1024 * 1024
const DEFAULT_HEADER_READ = 64 * 1024
# Blocks this close together are fetched in one read by readcolumns
const COALESCE_GAP = 16 * 1024

# What a table's variables and objects share: the source, the codec and the cache
struct MeldData
    source::ByteSource
    comp::Any
    codec::Any
    datastart::Int64      # the end of the header: no block may start before it (1.3.3)
    cache::ColumnCache
    lock::ReentrantLock   # around the cache
end

# An offset or length: an unsigned integer below 2^63, else nothing (6.4: missing data). A
# uint 64 above typemax(Int64) is valid msgpack but no file is that large.
uintvalue(x) = x isa Int64 && x >= 0 ? x : nothing

function locate(entry::ReconDict)
    i = uintvalue(hget(entry, "i"))
    l = uintvalue(hget(entry, "l"))
    (i === nothing || l === nothing) && return nothing
    return (Int64(i), Int64(l))
end

"""
    MeldTable <: ReconTable

A table of a meld file. Fields: `name`, `metadata` (`tmeta`), `variables` (every name in
`vars`, signals and aliases alike, in the writer's order; a repeated name counts once). See
[`ReconTable`](@ref) for what it does: each column is read from its block when first asked
for, then kept untransformed in the reader's cache.
"""
struct MeldTable <: ReconTable
    data::MeldData
    name::String
    metadata::ReconDict
    variables::Vector{String}
    index::Dict{String,ReconDict}   # variable → its toff entry
    vmeta::ReconDict
    warned::Set{String}
end

function MeldTable(data::MeldData, name::String, tab::ReconDict)
    toff = asmap(hget(tab, "toff"))
    vars = hget(tab, "vars")
    variables = String[]
    index = Dict{String,ReconDict}()
    if vars isa Vector{Any}
        for v in vars
            # 4.2: names are unique; the first wins. Names that are not strings are skipped.
            if v isa String && !haskey(index, v)
                push!(variables, v)
                index[v] = asmap(hget(toff, v))
            end
        end
    end
    return MeldTable(data, name, asmap(hget(tab, "tmeta")), variables, index,
        asmap(hget(tab, "vmeta")), Set{String}())
end

"""
    MeldObject <: ReconObject

An object of a meld file. Fields: `name`, `metadata` (`ometa`). [`fields`](@ref) reads and
decodes its block each time it is called.
"""
struct MeldObject <: ReconObject
    data::MeldData
    name::String
    metadata::ReconDict
    location::Union{Tuple{Int64,Int64},Nothing}
end

"""
    MeldReader <: ReconFile

A meld file open for reading, made by [`openmeld`](@ref) (or [`openrecon`](@ref)). Opening
reads only the header; each column's block is read when first asked for. Fields:

- `format`: `:meld`;
- `metadata`: the file metadata (`fmeta`);
- `codec`: how the blocks are stored (CLARIFICATIONS 7): `:none` (`comp` absent, nil or
  `false`), `:gzip` (`"gzip"`), `:bzip2` (`true`), or `comp` itself when this reader cannot
  decompress it (another string, a number, ...): then the header reads but the data throws
  [`UnsupportedCodecError`](@ref) (7.5);
- `tables`, `objects`: vectors of [`MeldTable`](@ref) and [`MeldObject`](@ref), in header
  order.

See [`ReconFile`](@ref) for what it does, and [`clearcache!`](@ref). `close` closes a source
the reader opened (from a path or URL); a [`ByteSource`](@ref) passed in is the caller's.
"""
struct MeldReader <: ReconFile
    format::Symbol
    metadata::ReconDict
    codec::Any
    tables::Vector{MeldTable}
    objects::Vector{MeldObject}
    data::MeldData
    source::ByteSource
    own::Bool
end

"""
    openmeld(source; cachebytes = 64 MiB, headerread = 64 KiB, kwargs...) -> MeldReader
    openmeld(f, source; kwargs...)

Opens a meld file and reads its header. `source` is a path, a URL (read with HTTP `Range`
requests: one for the header, one per column or run of columns), bytes, a seekable `IO`, or a
[`ByteSource`](@ref); other keyword arguments go to [`bytesource`](@ref) (`mmap = true` for a
path, `headers` for a URL, ...). The first `headerread` bytes are read at once: the header
usually fits, so opening costs one read (CLARIFICATIONS 10).

Decoded columns are kept untransformed in a cache of at most `cachebytes` bytes (least recently
used first out; 0 turns it off), keyed by block and filter, so an alias reuses its signal's
column.

With a function first, calls `f(reader)`, closes the reader, and returns `f`'s result.

Throws [`ReconFormatError`](@ref) if this is not a meld file (kind `:identifier`) or its header
is damaged; a codec this reader cannot decompress is reported only when data is read.
"""
function openmeld(x; cachebytes::Integer = DEFAULT_CACHE_BYTES,
    headerread::Integer = DEFAULT_HEADER_READ, kwargs...)
    src, own = opensource(x; kwargs...)
    try
        return MeldReader(src, own, cachebytes, headerread)
    catch
        own && close(src)
        rethrow()
    end
end

openmeld(f::Function, x; kwargs...) = withreader(f, openmeld(x; kwargs...))

function withreader(f, r)
    try
        return f(r)
    finally
        close(r)
    end
end

function MeldReader(src::ByteSource, own::Bool, cachebytes::Integer, headerread::Integer)
    cachebytes >= 0 || throw(ArgumentError("cachebytes must be non-negative, not $cachebytes"))
    header, stop = readheader(src, MELD_ID, headerread)
    comp = hget(header, "comp")
    data = MeldData(src, comp, codec_of(comp), stop, ColumnCache(cachebytes), ReentrantLock())
    tabs = asmap(hget(header, "tabs"))
    tables = MeldTable[MeldTable(data, n, asmap(tabs[n])) for n in stringkeys(tabs)]
    objs = asmap(hget(header, "objs"))
    objects = MeldObject[]
    for n in stringkeys(objs)
        o = asmap(objs[n])
        push!(objects, MeldObject(data, n, asmap(hget(o, "ometa")), locate(o)))
    end
    return MeldReader(:meld, asmap(hget(header, "fmeta")), data.codec, tables, objects, data, src, own)
end

"""
    clearcache!(reader::MeldReader) -> reader

Forgets every cached column.
"""
function clearcache!(r::MeldReader)
    lock(() -> empty!(r.data.cache), r.data.lock)
    return r
end

function Base.show(io::IO, r::MeldReader)
    print(io, "MeldReader(", length(r.tables), " tables, ", length(r.objects), " objects, codec ")
    show(io, r.codec)
    print(io, ")")
end

function entry(t::MeldTable, v::AbstractString)
    e = get(t.index, v, nothing)
    e === nothing && throw(KeyError(v))
    return e
end

variablemetadata(t::MeldTable, v::AbstractString) = (entry(t, v); asmap(hget(t.vmeta, String(v))))
transformof(t::MeldTable, v::AbstractString) = (s = stored_transform(hget(entry(t, v), "t")); s isa String ? s : nothing)
isavailable(t::MeldTable, v::AbstractString) = locate(entry(t, v)) !== nothing
isavailable(o::MeldObject) = o.location !== nothing

# The block a variable's values are in; refuses missing data (6.4) and filters (7.7)
function block(t::MeldTable, v::AbstractString)::Block
    e = entry(t, v)
    loc = locate(e)
    loc === nothing && throw(MissingDataError("the data of $(t.name).$v was never written (6.4)"))
    f = hget(e, "f")
    f === nothing && return Block(loc[1], loc[2], false)
    if !(t.data.comp isa String) || f != "shuffle"
        throw(UnsupportedFilterError(f, "$(t.name).$v"))
    end
    return Block(loc[1], loc[2], true)
end

function checkcodec(d::MeldData)
    known_codec(d.codec) || throw(UnsupportedCodecError(d.comp))
    return nothing
end

function checkblock(d::MeldData, b::Block)
    if b.offset < d.datastart
        throw_format(:block, "a block at byte $(b.offset) overlaps the header, which ends at byte $(d.datastart) (1.3.3)")
    end
    return nothing
end

# A block's bytes as stored, decompressed
function blockbytes(d::MeldData, b::Block)
    checkcodec(d)
    checkblock(d, b)
    raw = readexactly(d.source, b.offset, b.length)
    return d.codec === :none ? raw : decompress(d.codec::Symbol, raw)
end

# A decompressed block as one untransformed column
function decodecolumn(bytes::AbstractVector{UInt8}, shuffle::Bool)::AbstractVector
    shuffle && return unshuffle(bytes)
    isempty(bytes) && throw_format(:column, "a column block is empty (5.3.4)")
    column, next = MsgPack.unpack_column(bytes, firstindex(bytes))
    if next != lastindex(bytes) + 1
        throw_format(:column, "$(lastindex(bytes) + 1 - next) bytes follow the column in its block")
    end
    return column
end

cached(d::MeldData, b::Block) = lock(() -> get(d.cache, b), d.lock)
store!(d::MeldData, b::Block, column) = lock(() -> (d.cache[b] = column), d.lock)

# A block's column, from the cache or read
function rawcolumn(d::MeldData, b::Block)::AbstractVector
    c = cached(d, b)
    c === nothing || return c
    column = decodecolumn(blockbytes(d, b), b.shuffle)
    store!(d, b, column)
    return column
end

function readcolumn(t::MeldTable, v::AbstractString)
    b = block(t, v)
    column = rawcolumn(t.data, b)
    return present(parsed_transform(stored_transform(hget(entry(t, v), "t")), "$(t.name).$v",
        t.warned, t.data.lock), column)
end

function readcolumns(t::MeldTable, vs::AbstractVector{<:AbstractString} = t.variables)
    blocks = Block[block(t, v) for v in vs]
    columns = columnsof(t.data, blocks)
    return AbstractVector[present(parsed_transform(stored_transform(hget(entry(t, v), "t")),
        "$(t.name).$v", t.warned, t.data.lock), columns[b]) for (v, b) in zip(vs, blocks)]
end

# Several blocks' columns, reading runs of blocks with small gaps between them in one read each
function columnsof(d::MeldData, blocks::Vector{Block})::Dict{Block,AbstractVector}
    out = Dict{Block,AbstractVector}()
    wanted = Block[]
    for b in unique(blocks)
        c = cached(d, b)
        c === nothing ? push!(wanted, b) : (out[b] = c)
    end
    isempty(wanted) && return out
    checkcodec(d)
    sort!(wanted; by = b -> (b.offset, b.length))
    foreach(b -> checkblock(d, b), wanted)
    i = 1
    while i <= length(wanted)
        # A run: blocks starting within COALESCE_GAP of the end of the run so far
        j = i
        stop = wanted[i].offset + wanted[i].length
        while j < length(wanted) && wanted[j+1].offset <= stop + COALESCE_GAP
            j += 1
            stop = max(stop, wanted[j].offset + wanted[j].length)
        end
        if i == j
            out[wanted[i]] = rawcolumn(d, wanted[i])
        else
            start = wanted[i].offset
            bytes = readexactly(d.source, start, stop - start)
            for b in view(wanted, i:j)
                raw = view(bytes, b.offset-start+1:b.offset-start+b.length)
                stored = d.codec === :none ? raw : decompress(d.codec::Symbol, raw)
                column = decodecolumn(stored, b.shuffle)
                store!(d, b, column)
                out[b] = column
            end
        end
        i = j + 1
    end
    return out
end

function rowcount(t::MeldTable)
    for v in t.variables
        isavailable(t, v) && return length(rawcolumn(t.data, block(t, v)))
    end
    return 0
end

function fields(o::MeldObject)
    loc = o.location
    loc === nothing && throw(MissingDataError("the fields of object $(o.name) were never written (6.4)"))
    value = MsgPack.decode(blockbytes(o.data, Block(loc[1], loc[2], false)))
    value isa ReconDict || throw_format(:object, "the block of object $(o.name) is not a map (5.4)")
    return value
end
