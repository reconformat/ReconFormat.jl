# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using DataFrames: DataFrame, nrow, ncol, names
using ReconFormat.MsgPack: encode

@testset "Tables.jl and openrecon" begin
    E = ReconDict()
    x = encode([1.0, 2.0, 3.0])
    meld = buildmeld(["T" => [("time", encode([0.0, 0.5, 1.0]), E), ("x", x, E), ("minus_x", x, ReconDict("t" => "inv")),
            ("n", encode([1, 2, 3]), E), ("s", encode(["a", "b", "c"]), E), ("gone", x, ReconDict("i" => "????"))],
        "Empty" => [("a", encode(Any[]), E)], "None" => []])
    wall = buildwall(ReconDict("tabs" => ReconDict("T" => ReconDict("sigs" => ["time", "x"],
            "als" => ReconDict("minus_x" => ReconDict("s" => "x", "t" => "inv"), "bad" => ReconDict("s" => "nope"))))),
        [ReconDict("T" => [0.0, 1.0]), ReconDict("T" => [0.5, 2.0])])

    @testset "meld" begin
        r = openrecon(meld)
        @test r isa MeldReader
        t = table(r, "T")
        @test Tables.istable(t) && Tables.columnaccess(t)
        cols = Tables.columns(t)
        @test cols isa ReconColumns
        @test Tables.columnnames(cols) == [:time, :x, :minus_x, :n, :s]     # gone is missing
        @test Tables.getcolumn(cols, :minus_x) == [-1.0, -2.0, -3.0]
        @test Tables.getcolumn(cols, 4) == [1, 2, 3]
        @test Tables.schema(cols).types == (Float64, Float64, Float64, Int64, Any)
        df = DataFrame(t)
        @test nrow(df) == 3 && ncol(df) == 5
        @test names(df) == ["time", "x", "minus_x", "n", "s"]
        @test df.minus_x == [-1.0, -2.0, -3.0]
        @test eltype(df.n) == Int64
        @test df.s == ["a", "b", "c"]
        df = DataFrame(table(r, "Empty"))
        @test nrow(df) == 0 && names(df) == ["a"]
        df = DataFrame(table(r, "None"))
        @test size(df) == (0, 0)
        @test Tables.columntable(t).x == [1.0, 2.0, 3.0]
        @test length(Tables.rowtable(t)) == 3
    end

    @testset "wall" begin
        w = openrecon(wall)
        @test w isa Wall
        df = DataFrame(table(w, "T"))
        @test names(df) == ["time", "x", "minus_x"]                         # bad is unavailable
        @test df.minus_x == [-1.0, -2.0]
        @test eltype(df.time) == Float64
    end

    @testset "openrecon" begin
        @test errkind(() -> openrecon(Vector{UInt8}("recon:xxxx:v01\0\0\0\0"))) == :identifier
        @test errkind(() -> openrecon(Vector{UInt8}("recon:meld:v02\0\0\0\0"))) == :identifier
        @test errkind(() -> openrecon(UInt8[])) == :identifier
        @test openrecon(r -> r.format, meld) === :meld
        @test openrecon(r -> r.format, wall) === :wall
        path = tempname()
        write(path, meld)
        @test openrecon(r -> readcolumn(r.tables[1], "x"), path; cachebytes = 0) == [1.0, 2.0, 3.0]
        @test openrecon(r -> r.format, path; mmap = true) === :meld
        @test_throws SystemError openrecon(path * ".none")
        @test_throws ArgumentError openrecon(path; nonsense = 1)
        # A ByteSource passed in is the caller's: closing the reader leaves it open
        io = open(path)
        src = IOSource(io; own = true)
        close(openrecon(src))
        @test isopen(io)
        close(io)
        # One opened here is closed
        r = openmeld(path)
        close(r)
        @test !isopen(r.source.io)
    end
end
