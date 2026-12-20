# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

"""
    ReconFormat.MsgPack

The msgpack decoder and encoder recon files are read and written with: our own, not
MsgPack.jl, so that every edge case matches the other recon implementations (pyrecon, the
reference, uses Python msgpack with `raw=False, strict_map_key=False,
unicode_errors="replace"`).

Decoding ([`unpack`](@ref), [`decode`](@ref), [`unpack_column`](@ref), [`skipvalue`](@ref))
gives:

| msgpack | Julia |
|---|---|
| nil | `nothing` |
| boolean | `Bool` |
| integer | `Int64`, or `UInt64` only above `typemax(Int64)`: every value exact |
| float 32 / float 64 | `Float32` / `Float64` |
| str | `String`, each ill-formed UTF-8 subpart replaced by U+FFFD |
| bin | `Vector{UInt8}` (a copy) |
| array | `Vector{Any}` |
| map | [`ReconDict`](@ref ReconFormat.ReconDict), keys in file order |

`ext` values are refused (recon defines none, CLARIFICATIONS 2.3.2), as is the never-used
byte `0xc1`. A container that declares more elements than there are bytes left is refused
before anything is allocated. Positions are 1-based indices into the byte vector.

Encoding ([`encode`](@ref)) is described there.
"""
module MsgPack

using ..ReconFormat: Bytes, ReconDict, ReconFormatError, throw_format, utf8_string

@noinline truncated(p::Int) = throw_format(:truncated, "the msgpack data ends early, at byte $p")

# A big-endian T at b[i:i+sizeof(T)-1]; the caller has checked the bounds. unsafe_load is an
# unaligned load (alignment 1), so any position is fine.
@inline function load(::Type{T}, b::Bytes, i::Int) where {T}
    return GC.@preserve b ntoh(unsafe_load(Ptr{T}(pointer(b, i))))
end

# An unsigned length of w bytes at p
@inline function readlen(b::Bytes, p::Int, n::Int, w::Int)::Tuple{Int,Int}
    p + w - 1 > n && truncated(p)
    len = w == 1 ? Int(@inbounds b[p]) : w == 2 ? Int(load(UInt16, b, p)) : Int(load(UInt32, b, p))
    return len, p + w
end

"""
    unpack(bytes::AbstractVector{UInt8}, pos::Integer = 1) -> (value, next)

Decodes the msgpack value that starts at `bytes[pos]` and returns it with the position just
after it. Types are as listed in [`MsgPack`](@ref ReconFormat.MsgPack).

Throws [`ReconFormatError`](@ref ReconFormat.ReconFormatError) with kind `:truncated`,
`:ext` or `:invalid`.
"""
function unpack(b::Bytes, pos::Integer = 1)
    pos >= 1 || throw(ArgumentError("position must be at least 1, not $pos"))
    return item(b, Int(pos), length(b))
end

unpack(b::AbstractVector{UInt8}, pos::Integer = 1) = rebase(unpack, b, pos)

# Runs f on a Vector copy of b, mapping positions in and out
function rebase(f, b::AbstractVector{UInt8}, pos::Integer)
    shift = firstindex(b) - 1
    v, p = f(Vector{UInt8}(b), pos - shift)
    return v, p + shift
end

"""
    decode(bytes::AbstractVector{UInt8}) -> value

Decodes the one msgpack value `bytes` holds: bytes after it are an error
([`ReconFormatError`](@ref ReconFormat.ReconFormatError) kind `:trailing`).
"""
function decode(b::AbstractVector{UInt8})
    v, p = unpack(b, firstindex(b))
    if p != lastindex(b) + 1
        throw_format(:trailing,
            "$(lastindex(b) + 1 - p) bytes follow the msgpack value, from byte $p")
    end
    return v
end

function item(b::Bytes, p::Int, n::Int)::Tuple{Any,Int}
    p > n && truncated(p)
    c = @inbounds b[p]
    p += 1
    if c <= 0x7f
        return Int64(c), p
    elseif c >= 0xe0
        return Int64(reinterpret(Int8, c)), p
    elseif c <= 0x8f
        return readmap(b, p, n, Int(c & 0x0f))
    elseif c <= 0x9f
        return readarray(b, p, n, Int(c & 0x0f))
    elseif c <= 0xbf
        return readstr(b, p, n, Int(c & 0x1f))
    elseif c == 0xc0
        return nothing, p
    elseif c == 0xc2
        return false, p
    elseif c == 0xc3
        return true, p
    elseif c == 0xca
        p + 3 > n && truncated(p)
        return reinterpret(Float32, load(UInt32, b, p)), p + 4
    elseif c == 0xcb
        p + 7 > n && truncated(p)
        return reinterpret(Float64, load(UInt64, b, p)), p + 8
    elseif c == 0xcc
        p > n && truncated(p)
        return Int64(@inbounds b[p]), p + 1
    elseif c == 0xcd
        p + 1 > n && truncated(p)
        return Int64(load(UInt16, b, p)), p + 2
    elseif c == 0xce
        p + 3 > n && truncated(p)
        return Int64(load(UInt32, b, p)), p + 4
    elseif c == 0xcf
        p + 7 > n && truncated(p)
        u = load(UInt64, b, p)
        return (u <= typemax(Int64) ? Int64(u) : u), p + 8
    elseif c == 0xd0
        p > n && truncated(p)
        return Int64(reinterpret(Int8, @inbounds b[p])), p + 1
    elseif c == 0xd1
        p + 1 > n && truncated(p)
        return Int64(load(Int16, b, p)), p + 2
    elseif c == 0xd2
        p + 3 > n && truncated(p)
        return Int64(load(Int32, b, p)), p + 4
    elseif c == 0xd3
        p + 7 > n && truncated(p)
        return load(Int64, b, p), p + 8
    elseif 0xc4 <= c <= 0xc6
        len, p = readlen(b, p, n, 1 << (c - 0xc4))
        p + len - 1 > n && truncated(p)
        return b[p:p+len-1], p + len
    elseif 0xd9 <= c <= 0xdb
        len, p = readlen(b, p, n, 1 << (c - 0xd9))
        return readstr(b, p, n, len)
    elseif c == 0xdc || c == 0xdd
        len, p = readlen(b, p, n, c == 0xdc ? 2 : 4)
        return readarray(b, p, n, len)
    elseif c == 0xde || c == 0xdf
        len, p = readlen(b, p, n, c == 0xde ? 2 : 4)
        return readmap(b, p, n, len)
    elseif c == 0xc1
        throw_format(:invalid, "found the never-used msgpack byte 0xc1 at byte $(p - 1)")
    else
        # 0xc7-0xc9, 0xd4-0xd8
        throw_format(:ext, "found a msgpack ext value at byte $(p - 1), which recon does not use")
    end
end

function readstr(b::Bytes, p::Int, n::Int, len::Int)::Tuple{String,Int}
    p + len - 1 > n && truncated(p)
    return utf8_string(b, p, len), p + len
end

function readarray(b::Bytes, p::Int, n::Int, len::Int)::Tuple{Vector{Any},Int}
    # Each element takes at least one byte: refuse impossible lengths before allocating
    len > n - p + 1 && truncated(p)
    v = Vector{Any}(undef, len)
    for i in 1:len
        v[i], p = item(b, p, n)
    end
    return v, p
end

function readmap(b::Bytes, p::Int, n::Int, len::Int)::Tuple{ReconDict,Int}
    # Each entry takes at least two bytes
    2 * len > n - p + 1 && truncated(p)
    d = ReconDict()
    sizehint!(d, len)
    for _ in 1:len
        k, p = item(b, p, n)
        v, p = item(b, p, n)
        d[k] = v   # a repeated key keeps its first position and its last value
    end
    return d, p
end

"""
    skipvalue(bytes::AbstractVector{UInt8}, pos::Integer = 1) -> next

The position just after the msgpack value that starts at `bytes[pos]`, without decoding it.
Refuses what [`unpack`](@ref) refuses.
"""
function skipvalue(b::Bytes, pos::Integer = 1)::Int
    pos >= 1 || throw(ArgumentError("position must be at least 1, not $pos"))
    n = length(b)
    p = Int(pos)
    pending = 1   # values still to skip
    while pending > 0
        pending -= 1
        p > n && truncated(p)
        c = @inbounds b[p]
        p += 1
        if c <= 0x7f || c >= 0xe0 || c == 0xc0 || c == 0xc2 || c == 0xc3
        elseif c <= 0x8f
            pending += 2 * Int(c & 0x0f)
        elseif c <= 0x9f
            pending += Int(c & 0x0f)
        elseif c <= 0xbf
            p += Int(c & 0x1f)
        elseif c == 0xcc || c == 0xd0
            p += 1
        elseif c == 0xcd || c == 0xd1
            p += 2
        elseif c == 0xca || c == 0xce || c == 0xd2
            p += 4
        elseif c == 0xcb || c == 0xcf || c == 0xd3
            p += 8
        elseif 0xc4 <= c <= 0xc6 || 0xd9 <= c <= 0xdb
            len, p = readlen(b, p, n, 1 << (c <= 0xc6 ? c - 0xc4 : c - 0xd9))
            p += len
        elseif c == 0xdc || c == 0xdd
            len, p = readlen(b, p, n, c == 0xdc ? 2 : 4)
            len > n - p + 1 && truncated(p)
            pending += len
        elseif c == 0xde || c == 0xdf
            len, p = readlen(b, p, n, c == 0xde ? 2 : 4)
            2 * len > n - p + 1 && truncated(p)
            pending += 2 * len
        elseif c == 0xc1
            throw_format(:invalid, "found the never-used msgpack byte 0xc1 at byte $(p - 1)")
        else
            throw_format(:ext, "found a msgpack ext value at byte $(p - 1), which recon does not use")
        end
        p > n + 1 && truncated(n + 1)
    end
    return p
end

skipvalue(b::AbstractVector{UInt8}, pos::Integer = 1) =
    skipvalue(Vector{UInt8}(b), pos - firstindex(b) + 1) + firstindex(b) - 1

include("column.jl")
include("encode.jl")

end # module MsgPack
