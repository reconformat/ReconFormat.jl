# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

"""
    openrecon(source; kwargs...) -> MeldReader or Wall
    openrecon(f, source; kwargs...)

Opens a recon file of either format, chosen by its identifier: [`openmeld`](@ref) for
`recon:meld:v01`, [`openwall`](@ref) for `recon:wall:v01`. Takes what they take; keyword
arguments that only one of them knows (`cachebytes`, `headerread`) are for melds.

Throws [`ReconFormatError`](@ref) of kind `:identifier` for anything else.
"""
function openrecon(x; cachebytes::Integer = DEFAULT_CACHE_BYTES,
    headerread::Integer = DEFAULT_HEADER_READ, kwargs...)
    src, own = opensource(x; kwargs...)
    try
        id = read(src, 0, 14)
        if id == codeunits(MELD_ID)
            return MeldReader(src, own, cachebytes, headerread)
        elseif id == codeunits(WALL_ID)
            return Wall(src, own)
        end
        throw_format(:identifier, "not a recon file: it starts $(repr(String(id))) (1.1.4)")
    catch
        own && close(src)
        rethrow()
    end
end

openrecon(f::Function, x; kwargs...) = withreader(f, openrecon(x; kwargs...))

"""
    canonical(file::ReconFile) -> ReconDict

A recon file's content in the canonical form of recon-spec's conformance fixtures
(`fixtures/README.md`): `format`, `metadata`, every table's variables (`metadata` and the
transformed `values`) and every object's `metadata` and `fields`. Each table's columns are read
with one [`readcolumns`](@ref). Variables and objects whose data is missing
([`isavailable`](@ref) false) are left out; other errors (a codec or filter this reader
cannot read, damaged data, a meld table whose columns differ in length) are thrown.
"""
function canonical(r::ReconFile)
    tables = ReconDict()
    for t in r.tables
        vs = String[v for v in t.variables if isavailable(t, v)]
        columns = readcolumns(t, vs)
        if !isempty(columns) && any(c -> length(c) != length(columns[1]), columns)
            throw_format(:column, "the columns of table $(t.name) differ in length (5.3.4)")
        end
        variables = ReconDict()
        for (v, c) in zip(vs, columns)
            variables[v] = ReconDict("metadata" => variablemetadata(t, v), "values" => c)
        end
        tables[t.name] = ReconDict("metadata" => t.metadata, "variables" => variables)
    end
    objects = ReconDict()
    for o in r.objects
        isavailable(o) || continue
        objects[o.name] = ReconDict("metadata" => o.metadata, "fields" => fields(o))
    end
    return ReconDict("format" => String(r.format), "metadata" => r.metadata, "tables" => tables,
        "objects" => objects)
end

"""
    dumpcanonical([io::IO,] x) -> String or nothing

Writes the canonical JSON of a recon file (see [`canonical`](@ref)) to `io`, followed by a
newline; without `io`, returns it as a `String`. `x` is a [`ReconFile`](@ref), or anything
[`openrecon`](@ref) opens (opened and closed here).

The JSON reads back exactly in other languages, as Python's `json` reads it: integers in
full (64-bit and beyond), floats as Julia's shortest round-trip form, which always has a `.` or
an exponent (so a whole double of 2^53 or more is not read back as an integer), float 32
values widened to the double they equal, `-0.0`, `NaN`, `Infinity` and `-Infinity`; strings
as UTF-8 with only `"`, `\\` and control characters escaped; binary values as arrays of
bytes; map keys that are not strings as Python's `json` writes them (`1`, `true`, `null`).
"""
function dumpcanonical(io::IO, x)
    if x isa ReconFile
        buf = IOBuffer()
        writejson(buf, canonical(x))
        write(buf, '\n')
        write(io, take!(buf))
    else
        openrecon(r -> dumpcanonical(io, r), x)
    end
    return nothing
end

dumpcanonical(x) = sprint(dumpcanonical, x)

writejson(io::IO, ::Nothing) = print(io, "null")
writejson(io::IO, x::Bool) = print(io, x ? "true" : "false")
writejson(io::IO, x::Integer) = print(io, x)
function writejson(io::IO, x::AbstractFloat)
    y = Float64(x)
    if isnan(y)
        print(io, "NaN")
    elseif isinf(y)
        print(io, y > 0 ? "Infinity" : "-Infinity")
    else
        print(io, y)   # shortest round trip, always with a '.' or an exponent
    end
end
writejson(io::IO, x::AbstractString) = writestring(io, x)
function writejson(io::IO, v::AbstractVector)
    print(io, '[')
    for (i, x) in enumerate(v)
        i > 1 && print(io, ',')
        writejson(io, x)
    end
    print(io, ']')
end
function writejson(io::IO, d::AbstractDict)
    print(io, '{')
    for (i, (k, x)) in enumerate(d)
        i > 1 && print(io, ',')
        writestring(io, jsonkey(k))
        print(io, ':')
        writejson(io, x)
    end
    print(io, '}')
end
writejson(::IO, x) = throw(ArgumentError("cannot write a $(typeof(x)) as JSON"))

# A map key as Python's json writes one that is not a string
jsonkey(k::AbstractString) = k
jsonkey(k::Bool) = k ? "true" : "false"
jsonkey(::Nothing) = "null"
jsonkey(k::Integer) = string(k)
jsonkey(k::AbstractFloat) = sprint(writejson, k)
jsonkey(k) = sprint(writejson, k)

function writestring(io::IO, s::AbstractString)
    print(io, '"')
    for c in codeunits(String(s))
        if c == UInt8('"')
            print(io, "\\\"")
        elseif c == UInt8('\\')
            print(io, "\\\\")
        elseif c < 0x20
            print(io, "\\u00", string(c; base = 16, pad = 2))
        else
            write(io, c)
        end
    end
    print(io, '"')
end

# The recon-dump command (bin/recon-dump.jl): prints a file's canonical JSON. Returns the exit
# status: 0, 1 if the file cannot be read, 2 for wrong arguments.
function dump_main(args::Vector{String}; out::IO = stdout, err::IO = stderr)::Int
    if length(args) != 1 || startswith(args[1], "-")
        println(err, "usage: recon-dump FILE|URL\nPrints a recon file's canonical JSON (recon-spec fixtures/README.md).")
        return 2
    end
    try
        openrecon(args[1]) do r
            dumpcanonical(out, r)
            if r isa Wall && (r.truncated || r.corrupt)
                println(err, "warning: file is truncated after its last complete entry")
            end
        end
        return 0
    catch e
        e isa InterruptException && rethrow()
        println(err, "recon-dump: ", sprint(showerror, e))
        return 1
    end
end
