# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Below this many entries a lookup scans the keys; at or above it a Dict index is kept.
const INDEX_FROM = 9

"""
    ReconDict() -> ReconDict
    ReconDict(pairs...) -> ReconDict
    ReconDict(iterable_of_pairs) -> ReconDict

An ordered dictionary: the type of every decoded msgpack map. Keys are kept in the order they
were first inserted, which for a decoded map is file order (metadata, header and object maps
in a recon file are ordered). Setting a key that is already there replaces its value and keeps
its position, so a map with a repeated key keeps the key's first position and its last value,
as Python's `dict` (and so pyrecon) does.

Keys and values are of any type (`ReconDict <: AbstractDict{Any,Any}`). Keys are compared with
`isequal`, as `Dict` does: so `1`, `1.0` and `true` are the same key, as in Python. Comparing two
`ReconDict`s with `==` ignores order, as for any `AbstractDict`.

Lookups scan the keys of small maps and use a hash index for maps of $(INDEX_FROM) or more
entries. `delete!` is O(n).

```jldoctest
julia> d = ReconDict("b" => 1, "a" => 2, "b" => 3);

julia> collect(keys(d))
2-element Vector{Any}:
 "b"
 "a"

julia> d["b"]
3
```
"""
mutable struct ReconDict <: AbstractDict{Any,Any}
    keys::Vector{Any}
    vals::Vector{Any}
    index::Union{Nothing,Dict{Any,Int}}
    ReconDict() = new(Any[], Any[], nothing)
end

ReconDict(kvs::Pair...) = ReconDict(kvs)

function ReconDict(kvs)
    d = ReconDict()
    for kv in kvs
        kv isa Pair || kv isa Tuple{Any,Any} ||
            throw(ArgumentError("ReconDict(kvs): expected pairs, got $(typeof(kv))"))
        d[first(kv)] = last(kv)
    end
    return d
end

# Position of key k, or 0
function slot(d::ReconDict, k)::Int
    index = d.index
    if index === nothing
        ks = d.keys
        @inbounds for i in eachindex(ks)
            isequal(ks[i], k) && return i
        end
        return 0
    end
    return get(index, k, 0)
end

function build_index!(d::ReconDict)
    index = Dict{Any,Int}()
    sizehint!(index, length(d.keys))
    for (i, k) in enumerate(d.keys)
        index[k] = i
    end
    d.index = index
    return d
end

Base.length(d::ReconDict) = length(d.keys)

function Base.iterate(d::ReconDict, i::Int = 1)
    i > length(d.keys) && return nothing
    return (d.keys[i] => d.vals[i], i + 1)
end

function Base.getindex(d::ReconDict, k)
    i = slot(d, k)
    i == 0 && throw(KeyError(k))
    return d.vals[i]
end

function Base.get(d::ReconDict, k, default)
    i = slot(d, k)
    return i == 0 ? default : d.vals[i]
end

function Base.get(f::Base.Callable, d::ReconDict, k)
    i = slot(d, k)
    return i == 0 ? f() : d.vals[i]
end

Base.haskey(d::ReconDict, k) = slot(d, k) != 0

function Base.setindex!(d::ReconDict, v, k)
    i = slot(d, k)
    if i == 0
        push!(d.keys, k)
        push!(d.vals, v)
        index = d.index
        if index !== nothing
            index[k] = length(d.keys)
        elseif length(d.keys) >= INDEX_FROM
            build_index!(d)
        end
    else
        d.vals[i] = v
    end
    return d
end

function Base.get!(f::Base.Callable, d::ReconDict, k)
    i = slot(d, k)
    i == 0 || return d.vals[i]
    v = f()
    d[k] = v
    return v
end

Base.get!(d::ReconDict, k, default) = get!(() -> default, d, k)

function Base.delete!(d::ReconDict, k)
    i = slot(d, k)
    i == 0 && return d
    deleteat!(d.keys, i)
    deleteat!(d.vals, i)
    if d.index !== nothing
        length(d.keys) >= INDEX_FROM ? build_index!(d) : (d.index = nothing)
    end
    return d
end

function Base.pop!(d::ReconDict, k)
    i = slot(d, k)
    i == 0 && throw(KeyError(k))
    v = d.vals[i]
    delete!(d, k)
    return v
end

function Base.pop!(d::ReconDict, k, default)
    i = slot(d, k)
    i == 0 && return default
    v = d.vals[i]
    delete!(d, k)
    return v
end

function Base.empty!(d::ReconDict)
    empty!(d.keys)
    empty!(d.vals)
    d.index = nothing
    return d
end

Base.empty(::ReconDict, ::Type{K} = Any, ::Type{V} = Any) where {K,V} = ReconDict()

function Base.copy(d::ReconDict)
    c = ReconDict()
    c.keys = copy(d.keys)
    c.vals = copy(d.vals)
    index = d.index
    c.index = index === nothing ? nothing : copy(index)
    return c
end

function Base.sizehint!(d::ReconDict, n::Integer)
    sizehint!(d.keys, n)
    sizehint!(d.vals, n)
    return d
end
