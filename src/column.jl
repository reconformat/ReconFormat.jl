# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Included in module MsgPack.

"""
    unpack_column(bytes::AbstractVector{UInt8}, pos::Integer = 1) -> (values, next)

Decodes the msgpack array that starts at `bytes[pos]` as one typed vector, and returns it with
the position just after it. A column of a recon table is such an array.

| elements | `values` |
|---|---|
| all float 64 | `Vector{Float64}` |
| all float 32 | `Vector{Float32}` |
| all integers | `Vector{Int64}`; `Vector{UInt64}` when some are above `typemax(Int64)` and none is negative |
| numbers of mixed kinds | `Vector{Float64}` when a `Float64` holds every value exactly |
| all booleans | `Vector{Bool}` |
| anything else (nil, strings, nested values, booleans with numbers, integers or numbers no one type holds exactly), or no elements | `Vector{Any}`, as [`unpack`](@ref) decodes them |

An array of one fixed-width format (all float 64, all float 32 or all int 64) is converted in
one pass of big-endian loads, without decoding each value; mixed formats (compact integers)
are decoded value by value into the narrowest type. A value that is not an array is a
[`ReconFormatError`](@ref ReconFormat.ReconFormatError) of kind `:type`.
"""
function unpack_column(b::Bytes, pos::Integer = 1)
    pos >= 1 || throw(ArgumentError("position must be at least 1, not $pos"))
    n = length(b)
    p = Int(pos)
    p > n && truncated(p)
    c = @inbounds b[p]
    if 0x90 <= c <= 0x9f
        len, p = Int(c & 0x0f), p + 1
    elseif c == 0xdc || c == 0xdd
        len, p = readlen(b, p + 1, n, c == 0xdc ? 2 : 4)
    else
        throw_format(:type, "expected a msgpack array at byte $p, found the byte 0x$(string(c; base = 16, pad = 2))")
    end
    len > n - p + 1 && truncated(p)
    len == 0 && return Any[], p
    c1 = @inbounds b[p]
    if c1 == 0xcb
        r = strided(Float64, b, p, n, len, 0xcb)
        r === nothing || return r
    elseif c1 == 0xca
        r = strided(Float32, b, p, n, len, 0xca)
        r === nothing || return r
    elseif c1 == 0xd3
        r = strided(Int64, b, p, n, len, 0xd3)
        r === nothing || return r
    end
    if c1 <= 0x7f || c1 >= 0xe0 || 0xcc <= c1 <= 0xd3
        r = integers(b, p, n, len)
        r === nothing || return r
    end
    values, next = readarray(b, p, n, len)
    return narrow(values), next
end

unpack_column(b::AbstractVector{UInt8}, pos::Integer = 1) = rebase(unpack_column, b, pos)

# len values of type T, each the marker byte then sizeof(T) big-endian bytes; nothing if some
# value has another format (or the data ends first: the slow path then reports where)
function strided(::Type{T}, b::Bytes, p::Int, n::Int, len::Int, marker::UInt8) where {T}
    w = sizeof(T) + 1
    p + w * len - 1 > n && return nothing
    @inbounds for k in 0:len-1
        b[p+w*k] == marker || return nothing
    end
    out = Vector{T}(undef, len)
    U = T === Float32 ? UInt32 : UInt64
    @inbounds for k in 1:len
        out[k] = reinterpret(T, load(U, b, p + w * (k - 1) + 1))
    end
    return out, p + w * len
end

# len integers into Int64s; nothing if some value is not an integer or is above typemax(Int64)
function integers(b::Bytes, p::Int, n::Int, len::Int)
    out = Vector{Int64}(undef, len)
    @inbounds for k in 1:len
        p > n && return nothing
        c = b[p]
        if c <= 0x7f
            out[k] = c
            p += 1
        elseif c >= 0xe0
            out[k] = reinterpret(Int8, c)
            p += 1
        elseif 0xcc <= c <= 0xd3
            w = 1 << ((c - 0xcc) & 0x03)
            p + w > n && return nothing
            if c == 0xcc
                out[k] = b[p+1]
            elseif c == 0xcd
                out[k] = load(UInt16, b, p + 1)
            elseif c == 0xce
                out[k] = load(UInt32, b, p + 1)
            elseif c == 0xcf
                u = load(UInt64, b, p + 1)
                u > typemax(Int64) && return nothing
                out[k] = reinterpret(Int64, u)
            elseif c == 0xd0
                out[k] = reinterpret(Int8, b[p+1])
            elseif c == 0xd1
                out[k] = load(Int16, b, p + 1)
            elseif c == 0xd2
                out[k] = load(Int32, b, p + 1)
            else
                out[k] = load(Int64, b, p + 1)
            end
            p += w + 1
        else
            return nothing
        end
    end
    return out, p
end

isnumber(x) = x isa Union{Float64,Float32,Int64,UInt64}
exact64(x) = x isa AbstractFloat || Float64(x) == x

# The narrowest vector type holding every value exactly, else the values as they are
function narrow(v::Vector{Any})
    if all(x -> x isa Bool, v)
        return Vector{Bool}(v)
    elseif all(x -> x isa Float32, v)
        return Vector{Float32}(v)
    elseif all(x -> x isa Int64, v)
        return Vector{Int64}(v)
    elseif all(x -> x isa Union{Int64,UInt64}, v)
        all(x -> x isa UInt64 || x >= 0, v) && return Vector{UInt64}(v)
    elseif all(isnumber, v) && all(exact64, v)
        return Vector{Float64}(v)
    end
    return v
end
