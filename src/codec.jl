# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# The codecs and the filter of compressed melds (CLARIFICATIONS 7): gzip (CodecZlib.jl), bzip2
# (CodecBzip2.jl) and the shuffle filter.

# The codec a meld's comp names: :none (absent, nil, false), :bzip2 (true), :gzip ("gzip"), or
# comp itself for any other value, which no data is read with (7.5). Bool is checked by type:
# comp 1 is not bzip2.
function codec_of(comp)
    (comp === nothing || comp === false) && return :none
    comp === true && return :bzip2
    comp isa String && comp == "gzip" && return :gzip
    return comp
end

known_codec(c) = c === :none || c === :gzip || c === :bzip2

# Deflate's largest ratio is 1032:1, so a gzip member of n bytes holds at most this many
# (as crecon bounds it): the output is never sized from the member's ISIZE field
gzip_limit(n::Int) = 1032 * n + 4096

# Decompresses one block of a file stored with codec (:gzip or :bzip2)
function decompress(codec::Symbol, raw::Bytes)::Vector{UInt8}
    if codec === :gzip
        if length(raw) < 18 || raw[1] != 0x1f || raw[2] != 0x8b
            throw_format(:codec, "a block is not a gzip member: it does not start 1F 8B (7.1)")
        end
        return inflate(GzipDecompressor(), raw, gzip_limit(length(raw)), "gzip")
    elseif codec === :bzip2
        if length(raw) < 4 || raw[1] != UInt8('B') || raw[2] != UInt8('Z') || raw[3] != UInt8('h')
            throw_format(:codec, "a block is not a bzip2 stream: it does not start BZh (7.1)")
        end
        # bzip2 can legitimately expand a block a million times (long runs), so its output is
        # bounded only by what decompresses, grown by doubling
        return inflate(Bzip2Decompressor(), raw, typemax(Int), "bzip2")
    end
    return Vector{UInt8}(raw)
end

decompress(codec::Symbol, raw::AbstractVector{UInt8}) = decompress(codec, Vector{UInt8}(raw))

# Runs one complete stream through a TranscodingStreams codec, into at most limit bytes. The
# stream must end exactly at the end of raw: a truncated stream, damage, or bytes after its end
# are a ReconFormatError of kind :codec.
function inflate(codec, raw::Bytes, limit::Int, name::String)::Vector{UInt8}
    err = TranscodingStreams.Error()
    TranscodingStreams.initialize(codec)
    try
        if TranscodingStreams.startproc(codec, :read, err) !== :ok
            throw_format(:codec, "the $name decoder failed to start")
        end
        n = length(raw)
        out = Vector{UInt8}(undef, min(limit, max(4 * n, 1024)))
        nin = 0
        nout = 0
        while true
            if nout == length(out)
                length(out) >= limit &&
                    throw_format(:codec, "a $name block of $n bytes decompresses to more than $limit bytes")
                resize!(out, min(limit, 2 * length(out)))
            end
            Δin, Δout, code = GC.@preserve raw out begin
                input = TranscodingStreams.Memory(pointer(raw) + nin, UInt(n - nin))
                output = TranscodingStreams.Memory(pointer(out) + nout, UInt(length(out) - nout))
                TranscodingStreams.process(codec, input, output, err)
            end
            nin += Δin
            nout += Δout
            code === :end && break
            if code === :error
                msg = isdefined(err, :error) ? sprint(showerror, err.error) : "unknown error"
                throw_format(:codec, "a $name block is damaged: $msg")
            end
            if Δin == 0 && Δout == 0 && nout < length(out)
                throw_format(:codec, "a $name block ends before its stream does")
            end
        end
        nin == n || throw_format(:codec, "$(n - nin) bytes follow the $name stream in its block")
        return resize!(out, nout)
    finally
        TranscodingStreams.finalize(codec)
    end
end

# The msgpack array header at the start of a shuffled block: (n, its size in bytes)
function shuffled_header(b::AbstractVector{UInt8})::Tuple{Int,Int}
    isempty(b) && throw_format(:column, "a shuffled block is empty (7.7)")
    c = b[1]
    if 0x90 <= c <= 0x9f
        return Int(c & 0x0f), 1
    elseif c == 0xdc && length(b) >= 3
        return Int(b[2]) << 8 | Int(b[3]), 3
    elseif c == 0xdd && length(b) >= 5
        return Int(b[2]) << 24 | Int(b[3]) << 16 | Int(b[4]) << 8 | Int(b[5]), 5
    end
    throw_format(:column, "a shuffled block does not start with a msgpack array header (7.7)")
end

"""
    unshuffle(block::AbstractVector{UInt8}) -> Vector{Float64} or Vector{Float32}

Reads a shuffled column (CLARIFICATIONS 7.7), after decompression: a msgpack array header of
`n`, then the byte planes of `n` records that are all float 64 (`CB` + 8 bytes) or all float 32
(`CA` + 4): the first byte of every record, then the second, and so on. The records are put
back together straight into the floats (an empty column is `Any[]`, as
[`MsgPack.unpack_column`](@ref ReconFormat.MsgPack.unpack_column) gives one). Anything else is
a [`ReconFormatError`](@ref) of kind `:column`.
"""
function unshuffle(b::AbstractVector{UInt8})
    n, head = shuffled_header(b)
    rest = length(b) - head
    if n == 0
        rest == 0 || throw_format(:column, "$rest bytes follow an empty shuffled column (7.7)")
        return Any[]
    end
    size = rest == 9 * n ? 9 : rest == 5 * n ? 5 : 0
    marker = size == 9 ? 0xcb : 0xca
    if size == 0 || any(!=(marker), view(b, firstindex(b)+head:firstindex(b)+head+n-1))
        throw_format(:column, "a shuffled block is not a column of floats of one width (7.7)")
    end
    return size == 9 ? unplane(Float64, b, head, n) : unplane(Float32, b, head, n)
end

function unplane(::Type{T}, b::AbstractVector{UInt8}, head::Int, n::Int) where {T}
    w = sizeof(T)
    out = Vector{T}(undef, n)
    # The records' bytes as memory holds them: a w × n matrix, one column per value
    rec = reshape(reinterpret(UInt8, out), w, n)
    first = firstindex(b) + head + n    # plane 1 (the markers) is skipped
    little = ENDIAN_BOM == 0x04030201
    @inbounds for p in 1:w
        row = little ? w - p + 1 : p    # byte p of a big-endian record
        plane = first + (p - 1) * n - 1
        for k in 1:n
            rec[row, k] = b[plane+k]
        end
    end
    return out
end

# ---------------------------------------------------------------- writing (L9)

# gzip's compression level for written blocks: zlib's default, as pyrecon's
const GZIP_LEVEL = 6

# One block as an independent gzip member (7.1). zlib writes no file name and mtime 0; the OS
# byte is set to 255 (unknown), as Python's gzip and crecon write it, so the header does not
# depend on the platform.
function gzip_member(raw::AbstractVector{UInt8})::Vector{UInt8}
    out = TranscodingStreams.transcode(GzipCompressor(; level = GZIP_LEVEL), Vector{UInt8}(raw))
    out[10] = 0xff
    return out
end

# A column of floats of one type, shuffled (7.7): its msgpack array header, then the byte planes
# of its records (the markers, then the first byte of every value's big-endian bytes, ...)
function shuffle_column(values::AbstractVector{T}) where {T<:Union{Float64,Float32}}
    n = length(values)
    head = IOBuffer()
    MsgPack.arrayheader(head, n, values)
    h = take!(head)
    w = sizeof(T)
    out = Vector{UInt8}(undef, length(h) + (w + 1) * n)
    copyto!(out, h)
    U = T === Float64 ? UInt64 : UInt32
    first = length(h)
    fill!(view(out, first+1:first+n), T === Float64 ? 0xcb : 0xca)
    @inbounds for p in 1:w
        shift = 8 * (w - p)       # byte p of a big-endian value
        plane = first + p * n
        for (k, x) in enumerate(values)
            out[plane+k] = (reinterpret(U, x) >> shift) % UInt8
        end
    end
    return out
end
