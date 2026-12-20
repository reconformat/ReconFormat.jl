# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Results held in memory (ReconData, ReconDataTable), the unit formatter and the hints for
# functions of extensions not loaded. The extensions themselves are tested in test/sciml.

import DataFrames
using DataFrames: DataFrame, colmetadata, metadata

using ReconFormat: ReconDataColumn, unitstring

# A value printed as given, as a unit object prints itself
struct Printed
    s::String
end
Base.show(io::IO, p::Printed) = print(io, p.s)

@testset "ReconData" begin
    cols = [
        ReconDataColumn("time", [0.0, 1.0, 1.0, 2.0], ReconDict("desc" => "Time", "units" => "s"), nothing, nothing),
        ReconDataColumn("x", [1.0, 2.0, 3.0, 4.0], ReconDict("kind" => "unknown"), nothing, nothing),
        ReconDataColumn("minus_x", [-1.0, -2.0, -3.0, -4.0], ReconDict("kind" => "observed"), "x", "inv"),
        ReconDataColumn("y", [2.0, 3.0, 4.0, 5.0], ReconDict(), "x", "aff(1,1)"),
    ]
    t = ReconDataTable(ReconDict("source" => "test"), cols)
    @test Tables.istable(t)
    @test Tables.columnnames(t) == [:time, :x, :minus_x, :y]
    @test Tables.getcolumn(t, :x) == [1.0, 2.0, 3.0, 4.0]
    @test Tables.rowcount(t) == 4
    @test aliasof(t, "minus_x") == "x"
    @test transformof(t, "y") == "aff(1,1)"
    @test aliasof(t, "x") === nothing
    df = DataFrame(t)
    @test names(df) == ["time", "x", "minus_x", "y"]
    @test metadata(df, "source") == "test"
    @test colmetadata(df, :time, "units") == "s"
    @test occursin("4 columns", sprint(show, t))

    @test_throws ArgumentError ReconDataTable(ReconDict(), [cols[1], cols[1]])
    @test_throws ArgumentError ReconDataTable(ReconDict(), [cols[1], cols[3]])            # alias of nothing
    @test_throws ArgumentError ReconDataTable(ReconDict(), [cols[2], cols[3],
        ReconDataColumn("z", [0.0], ReconDict(), "minus_x", nothing)])                 # alias of an alias

    d = ReconData(["run" => t], ["parameters" => ReconDataObject(ReconDict("k" => 2.0),
        ReconDict("units" => ReconDict("k" => "N/m")))], ReconDict("generator" => "test"))
    @test occursin("run", sprint(show, d))
    mktempdir() do dir
        for file in ("a.mld", "b.wll", "c.mld")
            path = joinpath(dir, file)
            kw = file == "c.mld" ? (compress = :gzip,) : (;)
            @test writerecon(path, d; metadata = Dict("extra" => 1), kw...) == path
            openrecon(path) do r
                @test r.metadata == ReconDict("generator" => "test", "extra" => 1)
                tt = table(r, "run")
                @test tt.metadata == ReconDict("source" => "test")
                @test tt.variables == ["time", "x", "minus_x", "y"]
                r isa Wall && @test aliasof(tt, "minus_x") == "x"
                @test transformof(tt, "minus_x") == "inv"
                @test readcolumn(tt, "minus_x") == [-1.0, -2.0, -3.0, -4.0]
                @test readcolumn(tt, "y") == [2.0, 3.0, 4.0, 5.0]
                @test variablemetadata(tt, "time") == ReconDict("desc" => "Time", "units" => "s")
                o = object(r, "parameters")
                @test fields(o) == ReconDict("k" => 2.0)
                @test o.metadata == ReconDict("units" => ReconDict("k" => "N/m"))
            end
        end
        # A ReconDataTable on its own, aliases kept
        path = joinpath(dir, "t.mld")
        writerecon(path, t; name = "T")
        openmeld(path) do r
            @test transformof(table(r, "T"), "y") == "aff(1,1)"
            @test readcolumn(table(r, "T"), "y") == [2.0, 3.0, 4.0, 5.0]
        end
    end

    # The time series todiffeqarray and the interpolants read
    ts = ReconFormat.timeseries(t)
    @test ts[1] == "time"
    @test ts[2] == [0.0, 1.0, 1.0, 2.0]
    @test ts[3] == ["x", "minus_x", "y"]
    ts = ReconFormat.timeseries(d; tablename = "run")
    @test ts[5] == ReconDict("k" => 2.0)
    ts = ReconFormat.timeseries((a = [1, 2], s = ["p", "q"], b = [0.5, 1.5]))
    @test ts[1] == "a" && ts[3] == ["b"]                  # no time column: the first; strings left out
end

@testset "unitstring" begin
    @test unitstring(nothing) === nothing
    @test unitstring("  ") === nothing
    @test unitstring("m/s") == "m/s"
    @test unitstring(:V) == "V"
    # As DynamicQuantities prints quantities and dimensions, and Unitful units
    @test unitstring(Printed("1.0 m s⁻¹")) == "m/s"
    @test unitstring(Printed("m s⁻¹")) == "m/s"
    @test unitstring(Printed("1.0 kg m² s⁻²")) == "kg.m2/s2"
    @test unitstring(Printed("1.0 W m⁻² K⁻¹")) == "W/(m2.K)"
    @test unitstring(Printed("1.0 s⁻¹")) == "1/s"
    @test unitstring(Printed("1.0")) == "1"
    @test unitstring(Printed("m s^-1")) == "m/s"
    @test unitstring(Printed("kg m^2")) == "kg.m2"
    @test unitstring(Printed("1000.0 m")) == "1000.0 m"           # scaled: as printed
    @test unitstring(Printed("1.0 m¹ᐟ²")) == "1.0 m¹ᐟ²"            # not an integer power: as printed
end

@testset "extension hints" begin
    if Base.get_extension(ReconFormat, :ReconFormatSciMLExt) === nothing
        e = try
            recondata(1)
        catch err
            err
        end
        @test e isa MethodError
        @test occursin("ReconFormatSciMLExt", sprint(showerror, e))
    end
    if Base.get_extension(ReconFormat, :ReconFormatDataInterpolationsExt) === nothing
        e = try
            interpolants(1)
        catch err
            err
        end
        @test occursin("DataInterpolations", sprint(showerror, e))
    end
end
