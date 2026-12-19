# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Included in module MsgPack.

"""
    encode(value) -> Vector{UInt8}
    encode(io::IO, value) -> io

Encodes a value as msgpack, returning the bytes or writing them to `io`.

| Julia | msgpack |
|---|---|
| `nothing`, `missing` | nil |
| `Bool` | boolean |
| `Float64` | float 64, always (never narrowed, never written as an integer) |
| `Float32`, `Float16` | float 32 |
| other `Integer` | the smallest integer format that holds it (positive values unsigned, negative signed) |
| `AbstractString`, `Symbol`, `AbstractChar` | str (the string must be valid UTF-8) |
| `AbstractVector{UInt8}` | bin: bytes are binary data, as [`unpack`](@ref) returns bin |
| other `AbstractVector`, `Tuple` | array |
| `AbstractDict` | map, in the dictionary's iteration order ([`ReconDict`](@ref ReconFormat.ReconDict) keeps insertion order; `Dict` has none) |
| `NamedTuple` | map from the field names, in order |

Anything else (integers beyond the 64-bit ranges, other floats, matrices, other types) throws
an `ArgumentError`. `decode(encode(x))` gives `x` back for the types [`decode`](@ref) returns.
"""
function encode(value)::Vector{UInt8}
    io = IOBuffer()
    enc(io, value)
    return take!(io)
end

function encode(io::IO, value)
    enc(io, value)
    return io
end

@noinline unsupported(x, why = "") =
    throw(ArgumentError("cannot encode a value of type $(typeof(x)) as msgpack$why"))

enc(io::IO, ::Nothing) = write(io, 0xc0)
enc(io::IO, ::Missing) = write(io, 0xc0)
enc(io::IO, x::Bool) = write(io, x ? 0xc3 : 0xc2)
enc(io::IO, x::Float64) = write(io, 0xcb, hton(reinterpret(UInt64, x)))
enc(io::IO, x::Float32) = write(io, 0xca, hton(reinterpret(UInt32, x)))
enc(io::IO, x::Float16) = enc(io, Float32(x))
enc(io::IO, x::AbstractFloat) = unsupported(x, ": only Float64, Float32 and Float16 are written")

function enc(io::IO, x::Integer)
    if x >= 0
        if x <= 0x7f
            write(io, UInt8(x))
        elseif x <= typemax(UInt8)
            write(io, 0xcc, UInt8(x))
        elseif x <= typemax(UInt16)
            write(io, 0xcd, hton(UInt16(x)))
        elseif x <= typemax(UInt32)
            write(io, 0xce, hton(UInt32(x)))
        elseif x <= typemax(UInt64)
            write(io, 0xcf, hton(UInt64(x)))
        else
            unsupported(x, ": $x is beyond the 64-bit range")
        end
    else
        if x >= -32
            write(io, reinterpret(UInt8, Int8(x)))
        elseif x >= typemin(Int8)
            write(io, 0xd0, Int8(x))
        elseif x >= typemin(Int16)
            write(io, 0xd1, hton(Int16(x)))
        elseif x >= typemin(Int32)
            write(io, 0xd2, hton(Int32(x)))
        elseif x >= typemin(Int64)
            write(io, 0xd3, hton(Int64(x)))
        else
            unsupported(x, ": $x is beyond the 64-bit range")
        end
    end
    return nothing
end

function enc(io::IO, x::AbstractString)
    s = String(x)
    isvalid(s) || unsupported(x, ": the string is not valid UTF-8")
    n = ncodeunits(s)
    if n < 32
        write(io, 0xa0 | UInt8(n))
    elseif n <= typemax(UInt8)
        write(io, 0xd9, UInt8(n))
    elseif n <= typemax(UInt16)
        write(io, 0xda, hton(UInt16(n)))
    elseif n <= typemax(UInt32)
        write(io, 0xdb, hton(UInt32(n)))
    else
        unsupported(x, ": a string of $n bytes is too long")
    end
    write(io, s)
    return nothing
end

enc(io::IO, x::Symbol) = enc(io, String(x))
enc(io::IO, x::AbstractChar) = enc(io, string(x))

function enc(io::IO, x::AbstractVector{UInt8})
    n = length(x)
    if n <= typemax(UInt8)
        write(io, 0xc4, UInt8(n))
    elseif n <= typemax(UInt16)
        write(io, 0xc5, hton(UInt16(n)))
    elseif n <= typemax(UInt32)
        write(io, 0xc6, hton(UInt32(n)))
    else
        unsupported(x, ": $n bytes of binary data is too long")
    end
    write(io, x)
    return nothing
end

function arrayheader(io::IO, n::Integer, x)
    if n < 16
        write(io, 0x90 | UInt8(n))
    elseif n <= typemax(UInt16)
        write(io, 0xdc, hton(UInt16(n)))
    elseif n <= typemax(UInt32)
        write(io, 0xdd, hton(UInt32(n)))
    else
        unsupported(x, ": $n elements are too many")
    end
    return nothing
end

function mapheader(io::IO, n::Integer, x)
    if n < 16
        write(io, 0x80 | UInt8(n))
    elseif n <= typemax(UInt16)
        write(io, 0xde, hton(UInt16(n)))
    elseif n <= typemax(UInt32)
        write(io, 0xdf, hton(UInt32(n)))
    else
        unsupported(x, ": $n entries are too many")
    end
    return nothing
end

function enc(io::IO, x::Union{AbstractVector,Tuple})
    arrayheader(io, length(x), x)
    for v in x
        enc(io, v)
    end
    return nothing
end

# Columns of fixed-width values: one buffer, not a write per value
function enc(io::IO, x::AbstractVector{T}) where {T<:Union{Float64,Float32}}
    arrayheader(io, length(x), x)
    w = sizeof(T) + 1
    buf = Vector{UInt8}(undef, w * length(x))
    marker = T === Float64 ? 0xcb : 0xca
    U = T === Float64 ? UInt64 : UInt32
    GC.@preserve buf for (k, v) in enumerate(x)
        i = w * (k - 1) + 1
        @inbounds buf[i] = marker
        unsafe_store!(Ptr{U}(pointer(buf, i + 1)), hton(reinterpret(U, v)))
    end
    write(io, buf)
    return nothing
end

enc(io::IO, x::AbstractArray) = unsupported(x, ": only vectors are written (as arrays)")

function enc(io::IO, x::AbstractDict)
    mapheader(io, length(x), x)
    for (k, v) in x
        enc(io, k)
        enc(io, v)
    end
    return nothing
end

function enc(io::IO, x::NamedTuple)
    mapheader(io, length(x), x)
    for (k, v) in pairs(x)
        enc(io, String(k))
        enc(io, v)
    end
    return nothing
end

enc(io::IO, x) = unsupported(x)
