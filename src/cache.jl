# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Where a meld block is: its absolute 0-based offset and stored length, and whether it is
# shuffled (7.7). The key of a cached column: an alias shares its base signal's block, so it
# shares the decoded column too.
struct Block
    offset::Int64
    length::Int64
    shuffle::Bool
end

# Decoded, untransformed columns, least recently used first out, bounded by their size in bytes
mutable struct ColumnCache
    const limit::Int
    const entries::Dict{Block,Tuple{AbstractVector,Int,Int}}   # column, bytes, last use
    size::Int
    clock::Int
    hits::Int
    misses::Int
end

ColumnCache(limit::Integer) = ColumnCache(Int(limit), Dict{Block,Tuple{AbstractVector,Int,Int}}(), 0, 0, 0, 0)

# Roughly what a column holds: its data, or 16 bytes a value for boxed values
columnbytes(v::AbstractVector) = isbitstype(eltype(v)) ? sizeof(v) : 16 * length(v)

function Base.get(c::ColumnCache, k::Block)
    e = get(c.entries, k, nothing)
    if e === nothing
        c.misses += 1
        return nothing
    end
    c.hits += 1
    c.clock += 1
    c.entries[k] = (e[1], e[2], c.clock)
    return e[1]
end

function Base.setindex!(c::ColumnCache, column::AbstractVector, k::Block)
    bytes = columnbytes(column)
    bytes > c.limit && return column
    old = get(c.entries, k, nothing)
    old === nothing || (c.size -= old[2])
    c.clock += 1
    c.entries[k] = (column, bytes, c.clock)
    c.size += bytes
    while c.size > c.limit
        # The least recently used goes first
        oldest = argmin(k -> c.entries[k][3], keys(c.entries))
        c.size -= c.entries[oldest][2]
        delete!(c.entries, oldest)
    end
    return column
end

function Base.empty!(c::ColumnCache)
    empty!(c.entries)
    c.size = 0
    return c
end
