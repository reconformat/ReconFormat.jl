# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# The Tables.jl sink (writerecon) and the read/write matrix writer (bin/recon-write.jl)

import DataFrames
using DataFrames: DataFrame, metadata!, colmetadata!

# A column read back, nil as missing
asmissing(c) = [x === nothing ? missing : x for x in c]

@testset "writerecon and recon-write" begin
    df = DataFrame(
        time = [0.0, 0.5, 1.0],
        x = Union{Missing,Float64}[1.5, missing, 3.0],
        n = [1, 2, typemax(Int64)],
        f = Float32[0.25, 0.5, 0.75],
        ok = [true, false, true],
        s = ["a", "β", "c"],
        ms = Union{Missing,String}[missing, "q", "r"],
    )
    metadata!(df, "source", "test")
    colmetadata!(df, :time, "units", "s")
    colmetadata!(df, :time, "desc", "time")

    mktempdir() do dir
        for (file, kw) in (("a.mld", (;)), ("b.mld", (compress = :gzip,)), ("c.wll", (;)),
                           ("d.mld", (compress = :gzip, shuffle = false)))
            path = joinpath(dir, file)
            @test writerecon(path, df; name = "run", metadata = Dict("by" => "julia"),
                objects = ["params" => Dict("k" => 2.0)], kw...) == path
            openrecon(path) do r
                @test r.format === (endswith(file, ".wll") ? :wall : :meld)
                @test r.metadata == ReconDict("by" => "julia")
                t = table(r, "run")
                @test t.metadata == ReconDict("source" => "test")
                @test variablemetadata(t, "time") == ReconDict("desc" => "time", "units" => "s")
                @test variablemetadata(t, "x") == ReconDict()
                back = DataFrame(t)
                @test names(back) == names(df)
                for c in names(df)
                    @test isequal(asmissing(back[!, c]), df[!, c])
                end
                @test back.f isa Vector{Float32}
                @test back.n isa Vector{Int64}
                @test back.ok isa Vector{Bool}
                @test fields(object(r, "params")) == ReconDict("k" => 2.0)
            end
        end
        # Several tables, of different lengths; any Tables.jl table
        path = joinpath(dir, "two.mld")
        writerecon(path, "a" => df, "b" => (v = [1.0], w = ["x"]))
        openmeld(path) do r
            @test tablenames(r) == ["a", "b"]
            @test rowcount(table(r, "b")) == 1
            @test readcolumn(table(r, "b"), "w") == Any["x"]
        end
        # The format by keyword, to an IO
        io = IOBuffer()
        writerecon(io, (a = [1, 2],); format = :wall)
        @test openrecon(r -> r.format, take!(io)) === :wall
        @test_throws ArgumentError writerecon(joinpath(dir, "x.wll"), df; compress = :gzip)
        @test_throws ArgumentError writerecon(joinpath(dir, "x.mld"), df; format = :csv)
        @test_throws ArgumentError writerecon(joinpath(dir, "x.mld"), "a" => 1)
        @test_throws ArgumentError writerecon(joinpath(dir, "x.mld"), "a" => df, "a" => df)

        # recon-write: a matrix scenario, as tools/matrix.py gives it
        scenario = ReconDict(
            "description" => "test",
            "metadata" => ReconDict("title" => "t"),
            "tables" => Any[ReconDict(
                "name" => "T",
                "metadata" => ReconDict(),
                "signals" => Any[
                    ReconDict("name" => "time", "type" => "float64", "metadata" => ReconDict("units" => "s")),
                    ReconDict("name" => "y", "type" => "float32", "metadata" => ReconDict()),
                    ReconDict("name" => "i", "type" => "int", "metadata" => ReconDict()),
                ],
                "aliases" => Any[ReconDict("name" => "ay", "of" => "y", "transform" => "aff(2,1)", "metadata" => ReconDict()),
                                 ReconDict("name" => "same", "of" => "i", "transform" => nothing, "metadata" => ReconDict())],
                "rows" => Any[Any[0.0, 0.1, 1], Any[0.5, 0.2, typemax(UInt64)]],
            )],
            "objects" => Any[ReconDict("name" => "O", "metadata" => ReconDict(),
                "fields" => Any[ReconDict("a" => 1), ReconDict("a" => 2, "b" => "x")])],
        )
        sc = joinpath(dir, "s.msgpack")
        write(sc, MsgPack.encode(scenario))
        for out in ("s.wll", "s.mld")
            path = joinpath(dir, out)
            @test ReconFormat.write_main([sc, path]; err = IOBuffer()) == 0
            openrecon(path) do r
                @test r.format === (out == "s.wll" ? :wall : :meld)
                t = table(r, "T")
                @test readcolumn(t, "y") == Float32[0.1, 0.2]
                @test readcolumn(t, "ay") == 2 .* Float64.(Float32[0.1, 0.2]) .+ 1
                @test readcolumn(t, "same") == UInt64[1, typemax(UInt64)]
                @test variablemetadata(t, "time") == ReconDict("units" => "s")
                @test fields(object(r, "O")) == ReconDict("a" => 2, "b" => "x")
            end
        end
        @test ReconFormat.write_main([sc]; err = IOBuffer()) == 2
        @test ReconFormat.write_main([joinpath(dir, "nosuch"), joinpath(dir, "o.mld")]; err = IOBuffer()) == 1
    end
end
