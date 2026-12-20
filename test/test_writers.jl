# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# WallWriter and MeldWriter (L4), gzip and the shuffle filter (L9)


# A seekable IO that keeps only the bytes written to it, so a file can pass 4 GiB in memory
mutable struct SparseIO <: IO
    segments::Vector{Pair{Int,Vector{UInt8}}}
    pos::Int
    size::Int
end
SparseIO() = SparseIO(Pair{Int,Vector{UInt8}}[], 0, 0)
Base.position(io::SparseIO) = io.pos
Base.seek(io::SparseIO, n::Integer) = (io.pos = n; io)
Base.isopen(::SparseIO) = true
Base.isreadable(::SparseIO) = false
Base.iswritable(::SparseIO) = true
Base.flush(::SparseIO) = nothing
Base.write(io::SparseIO, x::UInt8) = write(io, [x])
function Base.unsafe_write(io::SparseIO, p::Ptr{UInt8}, n::UInt)
    b = unsafe_wrap(Array, p, n) |> copy
    for (k, (start, data)) in enumerate(io.segments)
        if start <= io.pos <= start + length(data)
            # Inside or at the end of a segment: overwrite, extending it
            stop = io.pos - start + length(b)
            length(data) < stop && resize!(data, stop)
            data[io.pos-start+1:stop] = b
            @goto done
        end
    end
    push!(io.segments, io.pos => b)
    @label done
    io.pos += length(b)
    io.size = max(io.size, io.pos)
    return n
end

struct SparseSource <: ByteSource
    io::SparseIO
end
function ReconFormat.readbytes(s::SparseSource, o::Int64, n::Int64)
    stop = min(o + n, s.io.size)
    out = zeros(UInt8, max(0, stop - o))
    for (start, data) in s.io.segments
        lo, hi = max(start, o), min(start + length(data), stop)
        lo < hi && (out[lo-o+1:hi-o] = data[lo-start+1:hi-start])
    end
    return out
end
ReconFormat.sourcesize(s::SparseSource) = s.io.size

@testset "writers" begin
    @testset "meld round trip" begin
        b = meldbytes(; metadata = (title = "run", n = 3)) do w
            t = addtable!(w, "T"; metadata = Dict("k" => [1, 2]))
            addsignal!(t, "time"; metadata = Dict(:units => "s"))
            addsignal!(t, "x")
            addsignal!(t, "i")
            addsignal!(t, "b")
            addsignal!(t, "s")
            addsignal!(t, "f32")
            addalias!(t, "nx", "x"; transform = "inv", metadata = Dict("units" => "m"))
            addalias!(t, "ax", "x"; transform = AffTransform(2.0, 1.0))
            addalias!(t, "same", "x"; transform = "")
            u = addtable!(w, "one")
            addsignal!(u, "v")
            o = addobject!(w, "O"; metadata = Dict("m" => 1))
            addobject!(w, "empty")
            finalize!(w)
            writecolumn!(t, "time", [0.0, 0.5, 1.0])
            writecolumn!(t, "x", [1.5, -2.0, 3.0])
            writecolumn!(t, "i", [1, typemax(Int64), -3])
            writecolumn!(t, :b, [true, false, true])
            writecolumn!(t, "s", ["a", "ü", missing])
            writecolumn!(t, "f32", Float32[0.1, 0.2, 0.3])
            writecolumn!(u, "v", [42.0])
            addfields!(o, Dict("a" => 1, "n" => Dict("x" => 1)))
            addfields!(o; n = Dict("y" => 2), c = nothing)
        end
        h, n = rawheader(b)
        @test collect(keys(h)) == ["fmeta", "tabs", "objs", "comp"]
        @test h["comp"] === false
        @test collect(keys(h["tabs"]["T"])) == ["vars", "toff", "tmeta", "vmeta"]
        @test h["tabs"]["T"]["vars"] == ["time", "x", "i", "b", "s", "f32", "nx", "ax", "same"]
        toff = h["tabs"]["T"]["toff"]
        @test toff["nx"]["i"] == toff["x"]["i"] && toff["nx"]["l"] == toff["x"]["l"]
        @test toff["nx"]["t"] == "inv" && toff["ax"]["t"] == "aff(2.0,1.0)"
        @test !haskey(toff["same"], "t")     # an empty transform is never written (8.1.4)
        @test !haskey(toff["x"], "f")
        @test collect(keys(h["tabs"]["T"]["vmeta"])) == ["time", "nx"]
        @test h["tabs"]["one"]["tmeta"] == ReconDict() && h["tabs"]["one"]["vmeta"] == ReconDict()
        # Offsets and lengths are 9-byte uint 64s, as reserved: no padding without the shuffle,
        # so the first block starts right after the header
        @test toff["time"]["i"] == 18 + n
        openmeld(b) do r
            @test r.metadata == ReconDict("title" => "run", "n" => 3)
            t = table(r, "T")
            @test t.metadata == ReconDict("k" => Any[1, 2])
            @test readcolumn(t, "time") == [0.0, 0.5, 1.0]
            @test readcolumn(t, "nx") == [-1.5, 2.0, -3.0]
            @test readcolumn(t, "ax") == [4.0, -3.0, 7.0]
            @test readcolumn(t, "same") == [1.5, -2.0, 3.0]
            @test readcolumn(t, "i") == [1, typemax(Int64), -3]
            @test readcolumn(t, "b") == [true, false, true]
            @test isequal(readcolumn(t, "s"), Any["a", "ü", nothing])
            @test readcolumn(t, "f32") isa Vector{Float32}
            @test variablemetadata(t, "nx") == ReconDict("units" => "m")
            @test readcolumn(table(r, "one"), "v") == [42.0]     # one value, still an array
            @test fields(object(r, "O")) == ReconDict("a" => 1, "n" => ReconDict("y" => 2), "c" => nothing)
            @test object(r, "O").metadata == ReconDict("m" => 1)
            @test fields(object(r, "empty")) == ReconDict()
        end
    end

    @testset "wall round trip and flushing" begin
        mktempdir() do dir
            path = joinpath(dir, "run.wll")
            w = WallWriter(path; metadata = Dict("a" => 1), flushbytes = 0)
            t = addtable!(w, "T")
            addsignal!(t, "time")
            addsignal!(t, "x")
            addalias!(t, "nx", "x"; transform = "inv")
            addalias!(t, "y", "x"; metadata = Dict("units" => "m"))
            o = addobject!(w, "O")
            finalize!(w)
            addrow!(t, [0.0, 1])
            addrow!(t, (time = 0.5, x = 2.5f0))
            addrow!(t, Dict("x" => missing, :time => 1.0))
            # A reader sees every row written so far while the file grows
            openwall(path) do r
                @test rowcount(table(r, "T")) == 3
                @test !istruncated(r)
                addrows!(t, [1.5 4.0; 2.0 5.0])
                addrows!(t, (time = [2.5, 3.0], x = [true, "s"]))
                addrows!(t, [[3.5, 6.0], (time = 4.0, x = 7.0)])
                addfields!(o, Dict("k" => 1, "m" => 1))
                refresh!(r)
                @test rowcount(table(r, "T")) == 9
                @test fields(object(r, "O")) == ReconDict("k" => 1, "m" => 1)
            end
            addfields!(o; k = 2)
            close(w)
            close(w)     # again: nothing
            @test !isopen(w)
            openwall(path) do r
                t = table(r, "T")
                @test r.metadata == ReconDict("a" => 1)
                @test t.signals == ["time", "x"] && t.aliases == ["nx", "y"]
                @test readcolumn(t, "time") == [0.0, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0]
                @test isequal(readcolumn(t, "x"), Any[1, 2.5f0, nothing, 4.0, 5.0, true, "s", 6.0, 7.0])
                @test readcolumn(t, "nx")[1] == -1
                @test variablemetadata(t, "y") == ReconDict("units" => "m")
                @test fields(object(r, "O")) == ReconDict("k" => 2, "m" => 1)
            end
        end
        # Entries wait for flushbytes, or flush()
        io = IOBuffer()
        w = WallWriter(io)
        t = addtable!(w, "T")
        addsignal!(t, "a")
        finalize!(w)
        n = position(io)
        addrow!(t, [1.0])
        @test position(io) == n
        flush(w)
        @test position(io) == n + 4 + 1 + 2 + 1 + 9
        close(w)
        @test isopen(io)     # an IO given is left open
        # Header keys as older readers need them
        h, _ = rawheader(take!(seekstart(io)))
        @test collect(keys(h)) == ["fmeta", "tabs", "objs"]
        @test collect(keys(h["tabs"]["T"])) == ["sigs", "als", "tmeta", "vmeta"]
    end

    @testset "gzip and the shuffle filter" begin
        for n in (0, 1, 15, 16, 70_000)
            x = [-1.0 + 2k / 70_000 for k in 0:n-1]
            b = meldbytes(; compress = :gzip) do w
                t = addtable!(w, "T")
                addsignal!(t, "x")
                addsignal!(t, "f")
                addsignal!(t, "i")
                addsignal!(t, "mixed")
                addsignal!(t, "anyf")
                addalias!(t, "nx", "x"; transform = "inv")
                addalias!(t, "ni", "i"; transform = "inv")
                finalize!(w)
                writecolumn!(t, "x", x)
                writecolumn!(t, "f", Float32.(x))
                writecolumn!(t, "i", collect(1:n))
                writecolumn!(t, "mixed", Any[isodd(k) ? 1.0 : 1.0f0 for k in 1:n])
                writecolumn!(t, "anyf", Any[v for v in x])
            end
            h, hlen = rawheader(b)
            @test h["comp"] == "gzip"
            toff = h["tabs"]["T"]["toff"]
            shuffled = n > 0
            @test haskey(toff["x"], "f") == shuffled
            @test haskey(toff["nx"], "f") == shuffled      # an alias carries its signal's filter
            @test haskey(toff["f"], "f") == shuffled
            @test haskey(toff["anyf"], "f") == shuffled
            @test !haskey(toff["i"], "f") && !haskey(toff["ni"], "f")
            @test haskey(toff["mixed"], "f") == (n == 1)     # all Float64 when n is 1
            # The header was reserved with the filter everywhere: shorter now, zeros up to the data
            first = minimum(e["i"] for e in values(toff))
            @test first > 18 + hlen
            @test all(==(0x00), b[19+hlen:first])
            # Every block a gzip member with a fixed header: mtime 0, OS unknown
            @test b[first+1:first+10] == [0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xff]
            openmeld(b) do r
                t = table(r, "T")
                @test readcolumn(t, "x") == x
                @test readcolumn(t, "nx") == -x
                @test readcolumn(t, "f") == Float32.(x)
                n > 0 && @test readcolumn(t, "f") isa Vector{Float32}
                @test readcolumn(t, "i") == collect(1:n)
                @test readcolumn(t, "ni") == -collect(1:n)
                @test readcolumn(t, "anyf") == x
                @test readcolumn(t, "mixed") == ones(n)
            end
        end
        # Compressed without the shuffle
        b = meldbytes(; compress = :gzip, shuffle = false) do w
            t = addtable!(w, "T")
            addsignal!(t, "x")
            finalize!(w)
            writecolumn!(t, "x", [1.0, 2.0])
        end
        h, _ = rawheader(b)
        @test !haskey(h["tabs"]["T"]["toff"]["x"], "f")
        @test openmeld(r -> readcolumn(table(r, "T"), "x"), b) == [1.0, 2.0]
        # The shuffle makes doubles compress better
        x = cumsum(fill(0.001, 100_000))
        sizes = [length(meldbytes(; compress = :gzip, shuffle = s) do w
            t = addtable!(w, "T")
            addsignal!(t, "x")
            finalize!(w)
            writecolumn!(t, "x", x)
        end) for s in (true, false)]
        @test sizes[1] < sizes[2]
    end

    @testset "offsets beyond 4 GiB" begin
        io = SparseIO()
        GIB4 = 2^32
        MeldWriter(io; compress = :gzip) do w
            t = addtable!(w, "T")
            addsignal!(t, "time")
            addsignal!(t, "x")
            addalias!(t, "nx", "x"; transform = "inv")
            o = addobject!(w, "o")
            finalize!(w)
            writecolumn!(t, "time", [0.0, 1.0])
            seek(io, GIB4 + 1000)      # as if 4 GiB of other data had been written
            writecolumn!(t, "x", [2.0, 3.0])
            addfields!(o; k = "v")
        end
        src = SparseSource(io)
        h, _ = rawheader(read(src, 0, 4096))
        @test h["tabs"]["T"]["toff"]["x"]["i"] == GIB4 + 1000
        @test h["objs"]["o"]["i"] > GIB4
        openmeld(src) do r
            t = table(r, "T")
            @test readcolumn(t, "time") == [0.0, 1.0]
            @test readcolumn(t, "nx") == [-2.0, -3.0]
            @test fields(object(r, "o")) == ReconDict("k" => "v")
        end
    end

    @testset "missing data" begin
        # Closed with signals never written: refused, or left missing (6.4)
        io = IOBuffer()
        w = MeldWriter(io)
        t = addtable!(w, "T")
        addsignal!(t, "a")
        addsignal!(t, "b")
        addalias!(t, "nb", "b"; transform = "inv")
        finalize!(w)
        writecolumn!(t, "a", [1.0])
        @test_throws InvalidStateException close(w)
        @test !isopen(w)
        io = IOBuffer()
        MeldWriter(io) do w
            t = addtable!(w, "T")
            addsignal!(t, "a")
            addsignal!(t, "b")
            addalias!(t, "nb", "b"; transform = "inv")
            finalize!(w)
            writecolumn!(t, "a", [1.0])
            close(w; allowmissing = true)
        end
        openmeld(take!(io)) do r
            t = table(r, "T")
            @test readcolumn(t, "a") == [1.0]
            @test !isavailable(t, "b") && !isavailable(t, "nb")
            @test_throws MissingDataError readcolumn(t, "nb")
        end
        # An unclosed meld: every place a placeholder, all data missing
        io = IOBuffer()
        w = MeldWriter(io)
        t = addtable!(w, "T")
        addsignal!(t, "a")
        finalize!(w)
        writecolumn!(t, "a", [1.0])
        openmeld(r -> (@test !isavailable(table(r, "T"), "a")), take!(seekstart(io)))
        # A do-block that throws closes the file, allowing missing data, and rethrows
        mktempdir() do dir
            path = joinpath(dir, "a.mld")
            @test_throws DomainError MeldWriter(path) do w
                t = addtable!(w, "T")
                addsignal!(t, "a")
                addsignal!(t, "b")
                finalize!(w)
                writecolumn!(t, "a", [1.0])
                throw(DomainError(1))
            end
            openmeld(path) do r
                @test readcolumn(table(r, "T"), "a") == [1.0]
                @test !isavailable(table(r, "T"), "b")
            end
            @test_throws DomainError WallWriter(w -> throw(DomainError(1)), joinpath(dir, "a.wll"))
            @test openwall(r -> tablenames(r), joinpath(dir, "a.wll")) == String[]
        end
    end

    @testset "misuse" begin
        w = MeldWriter(IOBuffer())
        t = addtable!(w, "T")
        addsignal!(t, "a")
        @test_throws ArgumentError addtable!(w, "T")          # 4.1
        @test_throws ArgumentError addobject!(w, "T")
        @test_throws ArgumentError addtable!(w, "")
        @test_throws ArgumentError addtable!(w, 1)
        @test_throws ArgumentError addtable!(w, String([0xff]))
        @test_throws ArgumentError addsignal!(t, "a")         # 4.2
        @test_throws ArgumentError addalias!(t, "a", "a")
        @test_throws ArgumentError addalias!(t, "x", "nosuch")
        addalias!(t, "b", "a")
        @test_throws ArgumentError addalias!(t, "c", "b")      # 5.2.1: no alias of an alias
        @test_throws InvalidTransformError addalias!(t, "c", "a"; transform = "neg")
        @test_throws ArgumentError addalias!(t, "c", "a"; transform = 1)
        @test_throws ArgumentError addsignal!(t, "c"; metadata = Dict(1 => 2))     # 2.3.3
        @test_throws ArgumentError addsignal!(t, "c"; metadata = Dict("m" => [1 2; 3 4]))
        @test_throws ArgumentError addsignal!(t, "c"; metadata = "units")
        @test_throws InvalidStateException writecolumn!(t, "a", [1.0])    # before finalize!
        finalize!(w)
        @test_throws InvalidStateException addsignal!(t, "c")
        @test_throws InvalidStateException addtable!(w, "U")
        @test_throws InvalidStateException finalize!(w)
        @test_throws ArgumentError writecolumn!(t, "b", [1.0])     # an alias has no data
        @test_throws ArgumentError writecolumn!(t, "x", [1.0])
        @test_throws ArgumentError writecolumn!(t, "a", [[1 2; 3 4]])
        writecolumn!(t, "a", [1.0])
        @test_throws ArgumentError writecolumn!(t, "a", [1.0])     # once
        close(w)
        @test_throws InvalidStateException writecolumn!(t, "a", [1.0])
        w = MeldWriter(IOBuffer())
        t = addtable!(w, "T")
        addsignal!(t, "a")
        addsignal!(t, "b")
        finalize!(w)
        writecolumn!(t, "a", [1.0, 2.0])
        @test_throws ArgumentError writecolumn!(t, "b", [1.0])     # 5.3.4
        @test_throws ArgumentError MeldWriter(IOBuffer(); shuffle = true)
        @test_throws ArgumentError MeldWriter(IOBuffer(); compress = :bzip2)
        @test_throws ArgumentError MeldWriter(1)
        @test_throws ArgumentError WallWriter(IOBuffer(); flushbytes = -1)

        # A refused row leaves nothing behind (9.3)
        io = IOBuffer()
        w = WallWriter(io; flushbytes = 0)
        t = addtable!(w, "T")
        addsignal!(t, "a")
        addsignal!(t, "b")
        o = addobject!(w, "O")
        @test_throws InvalidStateException addrow!(t, [1, 2])
        finalize!(w)
        addrow!(t, [1, 2])
        @test_throws ArgumentError addrow!(t, [1])
        @test_throws ArgumentError addrow!(t, [1, [1 2; 3 4]])
        @test_throws ArgumentError addrow!(t, (a = 1,))
        @test_throws ArgumentError addrow!(t, (a = 1, b = 2, c = 3))
        @test_throws ArgumentError addrow!(t, (a = 1, c = 3))
        @test_throws ArgumentError addrow!(t, 1)
        @test_throws ArgumentError addrows!(t, [1.0 2.0 3.0])
        @test_throws ArgumentError addrows!(t, (a = [1],))
        @test_throws ArgumentError addfields!(o, Dict(1 => 2))
        @test_throws ArgumentError addfields!(o, [1])
        addrow!(t, [3, 4])
        close(w)
        openwall(take!(io)) do r
            @test readcolumn(table(r, "T"), "a") == [1, 3]
            @test !iscorrupt(r) && !istruncated(r)
        end
    end
end
