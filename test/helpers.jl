# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Shared by the test files

hexbytes(s) = hex2bytes(replace(s, " " => ""))

# The error a call throws, for checking its kind
function caught(f)
    try
        f()
    catch e
        return e
    end
    return nothing
end
errkind(f) = (e = caught(f); e isa ReconFormatError ? e.kind : e)

# Float32 widened to Float64 everywhere in a decoded value (Python has one float type)
widen32(x) = x
widen32(x::Float32) = Float64(x)
widen32(v::Vector{Any}) = Any[widen32(x) for x in v]
widen32(d::ReconDict) = ReconDict(widen32(k) => widen32(v) for (k, v) in d)

# The contract every source keeps, checked against bytes it should hold
function check_source(src, data::Vector{UInt8})
    n = length(data)
    @test sourcesize(src) == n
    @test read(src, 0, n) == data
    @test read(src, 0, 0) == UInt8[]
    @test read(src, 3, 4) == data[4:7]
    @test read(src, n - 2, 10) == data[n-1:n]     # short only at the end
    @test read(src, n, 1) == UInt8[]
    @test read(src, n + 100, 5) == UInt8[]
    @test read(src, 0, typemax(Int64)) == data
    @test read(src, Int32(1), UInt8(2)) == data[2:3]
    @test read(src, 1, 1) isa Vector{UInt8}
    @test readexactly(src, 2, 3) == data[3:5]
    @test errkind(() -> readexactly(src, n - 2, 3)) == :truncated
    @test_throws ArgumentError read(src, -1, 1)
    @test_throws ArgumentError read(src, 0, -1)
    @test_throws ArgumentError read(src, typemax(Int64), 2)
    # The caller may change what it gets
    b = read(src, 0, 2)
    b[1] = ~b[1]
    @test read(src, 0, 1) == data[1:1]
end

using ReconFormat.MsgPack: encode

# A meld file: tables is a vector of name => [(variable, block, toff extras)], objects of
# name => block. A block given twice (the same object) is stored once, as an alias's is.
# comp = :absent leaves the key out. extras/objextras are added to the toff/objs entries.
function buildmeld(tables; objects = Pair{String,Vector{UInt8}}[], comp = :absent,
    fmeta = nothing, header = ReconDict(), pad = 0)
    blocks = Vector{UInt8}[]
    for (_, vars) in tables, (_, b, _) in vars
        any(x -> x === b, blocks) || push!(blocks, b)
    end
    for (_, b) in objects
        any(x -> x === b, blocks) || push!(blocks, b)
    end
    L = 0
    while true
        offsets = IdDict{Vector{UInt8},Int}()
        at = 18 + L + pad
        for b in blocks
            offsets[b] = at
            at += length(b)
        end
        h = copy(header)
        fmeta === nothing || (h["fmeta"] = fmeta)
        comp === :absent || (h["comp"] = comp)
        tabs = ReconDict()
        for (name, vars) in tables
            toff = ReconDict()
            for (v, b, extra) in vars
                e = ReconDict("i" => offsets[b], "l" => length(b))
                for (k, x) in extra
                    e[k] = x
                end
                toff[v] = e
            end
            tabs[name] = ReconDict("vars" => [v for (v, _, _) in vars], "toff" => toff)
        end
        h["tabs"] = tabs
        h["objs"] = ReconDict(name => ReconDict("i" => offsets[b], "l" => length(b)) for (name, b) in objects)
        bytes = encode(h)
        if length(bytes) == L
            out = UInt8[]
            append!(out, codeunits("recon:meld:v01"))
            append!(out, reinterpret(UInt8, [hton(UInt32(L))]))
            append!(out, bytes)
            append!(out, zeros(UInt8, pad))
            foreach(b -> append!(out, b), blocks)
            return out
        end
        L = length(bytes)
    end
end

# A wall: the header map, then each entry (a map, or raw bytes) with its length
function buildwall(header::ReconDict, entries = [])
    out = UInt8[]
    append!(out, codeunits("recon:wall:v01"))
    h = encode(header)
    append!(out, reinterpret(UInt8, [hton(UInt32(length(h)))]))
    append!(out, h)
    for e in entries
        append!(out, wallentry(e))
    end
    return out
end
wallentry(e::Vector{UInt8}) = vcat(reinterpret(UInt8, [hton(UInt32(length(e)))]), e)
wallentry(e) = wallentry(encode(e))

# A source that counts its reads
struct CountingSource <: ByteSource
    inner::ByteSource
    reads::Base.RefValue{Int}
end
CountingSource(bytes::Vector{UInt8}) = CountingSource(BytesSource(bytes), Ref(0))
ReconFormat.readbytes(s::CountingSource, o::Int64, n::Int64) = (s.reads[] += 1; read(s.inner, o, n))
ReconFormat.sourcesize(s::CountingSource) = sourcesize(s.inner)

# A column of doubles or singles shuffled (7.7)
function shuffled(v::Vector{T}) where {T<:Union{Float64,Float32}}
    n = length(v)
    head = n < 16 ? UInt8[0x90 | n] : n < 65536 ? UInt8[0xdc, n >> 8, n & 0xff] :
           UInt8[0xdd, (n >> 24) & 0xff, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff]
    w = sizeof(T)
    records = [vcat(T === Float64 ? 0xcb : 0xca, reverse(reinterpret(UInt8, [x]))) for x in v]   # big-endian
    planes = UInt8[records[k][p] for p in 1:w+1 for k in 1:n]
    return vcat(head, planes)
end

# Canonical JSON as tools/compare.py compares it: numbers by value (booleans are not
# numbers), integers exactly, objects by key whatever the order
isnum(x) = x isa Real && !(x isa Bool)
function jsonmatch(e, a)
    isnum(e) && isnum(a) && return e == a
    e isa Bool && return a isa Bool && e == a
    e === nothing && return a === nothing
    e isa AbstractString && return a isa AbstractString && e == a
    if e isa AbstractVector
        return a isa AbstractVector && length(e) == length(a) && all(jsonmatch(x, y) for (x, y) in zip(e, a))
    end
    if e isa AbstractDict
        a isa AbstractDict || return false
        Set(string.(keys(e))) == Set(string.(keys(a))) || return false
        return all(jsonmatch(e[k], a[k]) for k in keys(e))
    end
    return false
end

# recon-spec's compare_checks: a full dump against a sampled checks.json
function checksmatch(checks, actual)
    jsonmatch(checks["format"], actual["format"]) || return false
    jsonmatch(checks["metadata"], actual["metadata"]) || return false
    jsonmatch(checks["objects"], actual["objects"]) || return false
    tables = actual["tables"]
    Set(keys(checks["tables"])) == Set(keys(tables)) || return false
    for (name, tc) in checks["tables"]
        variables = tables[name]["variables"]
        tc["variable_count"] == length(variables) || return false
        for (v, s) in tc["samples"]
            haskey(variables, v) || return false
            vals = variables[v]["values"]
            tc["row_count"] === nothing || tc["row_count"] == length(vals) || return false
            jsonmatch(s["metadata"], variables[v]["metadata"]) || return false
            jsonmatch(s["first"], vals[1:min(3, end)]) || return false
            jsonmatch(s["last"], vals[max(1, end - 2):end]) || return false
        end
    end
    return true
end

# Written files (test_writers.jl, test_rewrite.jl, test_sink.jl)
using ReconFormat: MsgPack
# The header of a meld or wall in bytes: (header map, its length)
function rawheader(b::Vector{UInt8})
    n = Int(ntoh(reinterpret(UInt32, b[15:18])[1]))
    return MsgPack.decode(b[19:18+n]), n
end

function meldbytes(f; kwargs...)
    io = IOBuffer()
    MeldWriter(f, io; kwargs...)
    return take!(io)
end

function wallbytes(f; kwargs...)
    io = IOBuffer()
    WallWriter(f, io; kwargs...)
    return take!(io)
end

quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
