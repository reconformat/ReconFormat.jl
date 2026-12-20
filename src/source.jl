# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

"""
    ByteSource

Random access to the bytes of a file, wherever it is: in memory ([`BytesSource`](@ref)), in a
file or any seekable stream ([`IOSource`](@ref)), or behind a URL ([`URLSource`](@ref)).
Readers fetch only the byte ranges they need. [`bytesource`](@ref) makes one from a path, a
URL, bytes or a stream.

A source implements:

- `read(src, offset, n) -> Vector{UInt8}`: `n` bytes from the **0-based** byte `offset`, as
  recon's own offsets are (a meld's `i`, a wall's entry positions); fewer only where the file
  ends (none at or past the end). The vector is the caller's to keep.
- [`sourcesize`](@ref)`(src)`: the file's size in bytes, or `nothing` if it cannot be known.
- `close(src)`: releases what it holds (a file handle); a no-op for most.

Sources are safe to read from several tasks at once.
"""
abstract type ByteSource end

"""
    read(src::ByteSource, offset::Integer, n::Integer) -> Vector{UInt8}

`n` bytes of `src` from the 0-based byte `offset`, fewer only where the file ends. A negative
offset or count is an `ArgumentError`.
"""
function Base.read(src::ByteSource, offset::Integer, n::Integer)
    checkrange(offset, n)
    return readbytes(src, Int64(offset), Int64(n))::Vector{UInt8}
end

"""
    sourcesize(src::ByteSource) -> Union{Int64,Nothing}

The size in bytes of the file behind `src`, or `nothing` if it cannot be known (a server
that does not say). A file being written grows: each call asks again.
"""
function sourcesize end

Base.close(::ByteSource) = nothing

function checkrange(offset::Integer, n::Integer)
    0 <= offset <= typemax(Int64) || throw(ArgumentError("offset must be a non-negative Int64, not $offset"))
    0 <= n <= typemax(Int64) || throw(ArgumentError("count must be a non-negative Int64, not $n"))
    offset + Int128(n) <= typemax(Int64) || throw(ArgumentError("offset + count is beyond typemax(Int64)"))
    return nothing
end

"""
    readexactly(src::ByteSource, offset::Integer, n::Integer) -> Vector{UInt8}

Exactly `n` bytes from the 0-based `offset`: a [`ReconFormatError`](@ref) of kind
`:truncated` if the file ends first.
"""
function readexactly(src::ByteSource, offset::Integer, n::Integer)
    b = read(src, offset, n)
    if length(b) < n
        throw_format(:truncated,
            "the file ends at byte $(offset + length(b)), inside the $n bytes from byte $offset")
    end
    return b
end

# The bytes [offset, offset + n) of v, or fewer at its end
function slice(v::AbstractVector{UInt8}, offset::Int64, n::Int64)::Vector{UInt8}
    len = length(v)
    offset >= len && return UInt8[]
    first = firstindex(v) + offset
    return v[first:first+min(n, len - offset)-1]
end

"""
    BytesSource(bytes::AbstractVector{UInt8})

A source over bytes in memory (also what [`bytesource`](@ref) makes of a memory-mapped file).
The bytes are not copied: do not change them while the source is in use.
"""
struct BytesSource{V<:AbstractVector{UInt8}} <: ByteSource
    bytes::V
end

readbytes(src::BytesSource, offset::Int64, n::Int64) = slice(src.bytes, offset, n)
sourcesize(src::BytesSource) = Int64(length(src.bytes))

"""
    IOSource(io::IO; own::Bool = false)

A source over a seekable stream, such as an open file. Each read seeks and reads under a
lock, so tasks may share it. With `own = true`, `close(src)` closes `io` too (as it does
for the sources [`bytesource`](@ref) opens from a path).
"""
struct IOSource{T<:IO} <: ByteSource
    io::T
    own::Bool
    lock::ReentrantLock
end

IOSource(io::IO; own::Bool = false) = IOSource(io, own, ReentrantLock())

function readbytes(src::IOSource, offset::Int64, n::Int64)
    lock(src.lock) do
        io = src.io
        size = streamsize(io)
        offset >= size && return UInt8[]
        seek(io, offset)
        return read(io, min(n, size - offset))
    end
end

sourcesize(src::IOSource) = lock(() -> streamsize(src.io), src.lock)

# The stream's current length; the position is restored by the next read's seek
streamsize(io::IOStream) = Int64(filesize(io))
function streamsize(io::IO)
    here = position(io)
    size = Int64(position(seekend(io)))
    seek(io, here)
    return size
end

Base.close(src::IOSource) = (src.own && close(src.io); nothing)

"""
    bytesource(path::AbstractString; mmap = false) -> ByteSource
    bytesource(url::AbstractString; kwargs...) -> URLSource
    bytesource(bytes::AbstractVector{UInt8}) -> BytesSource
    bytesource(io::IO) -> IOSource
    bytesource(src::ByteSource) -> src
    bytesource(f, x; kwargs...)

A source over `x`. A string starting `http://` or `https://` (any case) is a URL: keyword
arguments go to [`URLSource`](@ref). Any other string is a file path, opened for reading
([`IOSource`](@ref), closed by `close`); with `mmap = true` the file is memory-mapped instead
([`BytesSource`](@ref): fast, but it does not see the file grow, and on Windows the file cannot
be deleted while the mapping is alive). A stream is not closed by `close(src)`.

With a function first, calls `f(src)` and then closes the source, returning `f`'s result.
"""
function bytesource(path::AbstractString; mmap::Bool = false, kwargs...)
    if isurl(path)
        mmap && throw(ArgumentError("mmap applies to files, not URLs"))
        return URLSource(path; kwargs...)
    end
    isempty(kwargs) || throw(ArgumentError("keyword arguments $(keys(kwargs)) apply to URLs only"))
    if mmap
        return BytesSource(open(io -> filesize(io) == 0 ? UInt8[] : Mmap.mmap(io), path, "r"))
    end
    return IOSource(open(path, "r"); own = true)
end

bytesource(bytes::AbstractVector{UInt8}) = BytesSource(bytes)
bytesource(io::IO) = IOSource(io)
bytesource(src::ByteSource) = src

function bytesource(f::Function, x; kwargs...)
    src = bytesource(x; kwargs...)
    try
        return f(src)
    finally
        close(src)
    end
end

isurl(s::AbstractString) = occursin(r"^https?://"i, s)
