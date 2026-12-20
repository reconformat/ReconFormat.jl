# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# ReconFormatMTKExt (with ReconFormatSciMLExt): ModelingToolkit systems with nested
# components, units, descriptions, bounds, an output, aliases, a DAE and a callback

using ModelingToolkit
import DynamicQuantities
using DynamicQuantities: @u_str
using OrdinaryDiffEqTsit5: Tsit5
using OrdinaryDiffEqRosenbrock: Rodas5P
import OrdinaryDiffEqNonlinearSolve      # the DAE's initialization
using DataFrames: DataFrame, colmetadata

const tu = ModelingToolkit.t          # time in seconds (DynamicQuantities is loaded)
const Du = ModelingToolkit.D

@component function Resistor(; name, R = 100.0)
    pars = @parameters R = R [unit = u"Ω", description = "Resistance", bounds = (0.0, Inf)]
    vars = @variables begin
        v(tu), [unit = u"V", description = "Voltage across the resistor"]
        i(tu), [unit = u"A", description = "Current"]
    end
    return System([v ~ R * i], tu, vars, pars; name)
end

@component function Capacitor(; name, C = 1.0e-3)
    pars = @parameters C = C [unit = u"F", description = "Capacitance"]
    vars = @variables begin
        v(tu) = 0.0, [unit = u"V", description = "Voltage across the capacitor"]
        i(tu), [unit = u"A"]
    end
    return System([Du(v) ~ i / C], tu, vars, pars; name)
end

@component function Circuit(; name)
    @named resistor = Resistor()
    @named capacitor = Capacitor()
    pars = @parameters V = 10.0 [unit = u"V", description = "Source voltage"]
    vars = @variables begin
        vout(tu), [unit = u"V", output = true, description = "Output voltage"]
        neg(tu), [unit = u"V"]
        shifted(tu), [unit = u"V"]
    end
    eqs = [
        resistor.v ~ V - capacitor.v,
        resistor.i ~ capacitor.i,
        vout ~ capacitor.v,
        neg ~ -capacitor.v,
        shifted ~ 2 * capacitor.v,
    ]
    return System(eqs, tu, vars, pars; systems = [resistor, capacitor], name)
end

const VOLT = "m2.kg/(s3.A)"

column(t, name) = Tables.getcolumn(t, Symbol(name))
meta(t, name) = ReconFormat.datacolumn(t, name).metadata

@testset "ModelingToolkit" begin
    @named circuit = Circuit()
    sys = mtkcompile(circuit)
    prob = ODEProblem(sys, [], (0.0, 0.5))
    sol = solve(prob, Tsit5())

    d = recondata(sol)
    t = last(d.tables[1])
    names = String.(Tables.columnnames(t))
    @test names[1] == "time"
    @test meta(t, "time")["units"] == "s"
    @test meta(t, "time")["desc"] == "Time"
    for (name, x) in (("capacitor.v", sys.capacitor.v), ("resistor.v", sys.resistor.v),
                      ("resistor.i", sys.resistor.i), ("vout", sys.vout), ("neg", sys.neg),
                      ("shifted", sys.shifted))
        @test name in names
        @test column(t, name) ≈ sol[x]
    end
    # DynamicQuantities keeps SI units in base dimensions: a volt is m2.kg/(s3.A)
    @test meta(t, "capacitor.v")["units"] == VOLT
    @test meta(t, "capacitor.v")["desc"] == "Voltage across the capacitor"
    @test meta(t, "capacitor.v")["component"] == "capacitor"
    @test meta(t, "capacitor.v")["symbol"] == "capacitor₊v"
    @test meta(t, "resistor.i")["units"] == "A"
    @test meta(t, "vout")["causality"] == "output"
    @test !haskey(meta(t, "vout"), "component")
    kinds = Dict(n => meta(t, n)["kind"] for n in names[2:end])
    @test count(==("unknown"), values(kinds)) == length(unknowns(sys))
    @test all(k -> k in ("unknown", "observed"), values(kinds))

    # Observed variables that are an unknown scaled and offset are aliases of it
    aliases = [c for c in ReconFormat.datacolumns(t) if c.of !== nothing]
    @test !isempty(aliases)
    for c in aliases
        @test kinds[c.of] == "unknown"
        @test kinds[c.name] == "observed"
        @test c.transform === nothing || parse_transform(c.transform) isa Transform
    end
    if kinds["capacitor.v"] == "unknown"
        @test aliasof(t, "vout") == "capacitor.v" && transformof(t, "vout") === nothing
        @test transformof(t, "neg") == "inv"
        @test transformof(t, "shifted") == "aff(2.0,0.0)"
    end

    # Parameters, with their units and descriptions in the object's metadata
    o = last(d.objects[1])
    @test o.fields["resistor.R"] == 100.0
    @test o.fields["capacitor.C"] == 1.0e-3
    @test o.fields["V"] == 10.0
    @test !any(k -> occursin("Initial", k), keys(o.fields))
    @test o.metadata["units"]["resistor.R"] == "m2.kg/(s3.A2)"
    @test o.metadata["desc"]["capacitor.C"] == "Capacitance"
    @test d.metadata["system"] == "circuit"

    mktempdir() do dir
        for (file, kw) in (("rc.mld", (compress = :gzip,)), ("rc.wll", (;)))
            path = joinpath(dir, file)
            writerecon(path, sol; kw...)
            openrecon(path) do r
                tt = table(r, "solution")
                @test Set(tt.variables) == Set(names)
                for n in names
                    @test readcolumn(tt, n) ≈ column(t, n)
                end
                @test variablemetadata(tt, "capacitor.v")["units"] == VOLT
                @test object(r, "parameters").metadata["units"]["V"] == VOLT
                @test r.metadata["system"] == "circuit"
            end
        end
        # Dense output at chosen times, observed variables included; no observed variables
        path = joinpath(dir, "dense.mld")
        ts = collect(0.0:0.05:0.5)
        writerecon(path, sol; saveat = ts, strip_prefix = "capacitor")
        openmeld(path) do r
            tt = table(r, "solution")
            @test readcolumn(tt, "time") == ts
            @test readcolumn(tt, "v") ≈ sol(ts; idxs = sys.capacitor.v).u
            @test readcolumn(tt, "resistor.i") ≈ sol(ts; idxs = sys.resistor.i).u
        end
        @test length(Tables.columnnames(recontable(sol; observed = false))) == 1 + length(unknowns(sys))

        # Back, and an interpolant to drive another model with the result
        A = todiffeqarray(joinpath(dir, "rc.mld"))
        @test A[Symbol("capacitor.v")] ≈ sol[sys.capacitor.v]
        itp = interpolant(joinpath(dir, "rc.mld"), "capacitor.v")
        @test itp(sol.t[5]) ≈ sol[sys.capacitor.v][5]
    end

    df = DataFrame(recontable(sol))
    @test colmetadata(df, Symbol("capacitor.v"), "units") == VOLT
end

@testset "ModelingToolkit DAE" begin
    t, D = ModelingToolkit.t_nounits, ModelingToolkit.D_nounits
    @variables x(t) = 1.0 [description = "State"] y(t) [guess = 0.5, description = "Algebraic"] z(t)
    @parameters k = 2.0
    @named dae = System([D(x) ~ -k * x + y, 0 ~ y^3 + y - x, z ~ 2x + 1], t)
    sys = mtkcompile(dae)
    sol = solve(ODEProblem(sys, [], (0.0, 1.0)), Rodas5P())
    tt = recontable(sol)
    @test column(tt, "x") ≈ sol[sys.x]
    @test column(tt, "y") ≈ sol[sys.y]
    y, x = column(tt, "y"), column(tt, "x")
    @test maximum(abs.(y .^ 3 .+ y .- x)) < 1.0e-5
    @test meta(tt, "y")["desc"] == "Algebraic"
    # An alias with an offset (no units here: a unitless constant would fail the unit check)
    @test column(tt, "z") ≈ 2 .* sol[sys.x] .+ 1
    @test aliasof(tt, "z") == "x" && transformof(tt, "z") == "aff(2.0,1.0)"
    @test !haskey(meta(tt, "time"), "units")
    @test last(recondata(sol).objects[1]).fields["k"] == 2.0
end

@testset "ModelingToolkit discretes" begin
    t, D = ModelingToolkit.t_nounits, ModelingToolkit.D_nounits
    @variables x(t) = 0.0
    @discretes c(t) = 0.0 [description = "Crossings"]
    @parameters rate = 1.0
    event = ModelingToolkit.SymbolicContinuousCallback([x ~ 0.5], [c ~ Pre(c) + 1];
        discrete_parameters = [c], iv = t)
    @named counter = System([D(x) ~ rate], t, [x], [c, rate]; continuous_events = [event])
    sys = mtkcompile(counter)
    sol = solve(ODEProblem(sys, [], (0.0, 1.0)), Tsit5())
    d = recondata(sol)
    tnames = first.(d.tables)
    @test tnames[1] == "solution"
    @test length(tnames) == 2 && startswith(tnames[2], "solution_discretes_")
    dt = last(d.tables[2])
    @test column(dt, "c")[end] == 1.0
    @test meta(dt, "c")["desc"] == "Crossings"
    @test meta(dt, "c")["kind"] == "discrete"
    @test !haskey(last(d.objects[1]).fields, "c")
    @test last(d.objects[1]).fields["rate"] == 1.0
    mktempdir() do dir
        path = joinpath(dir, "counter.mld")
        writerecon(path, sol)
        openmeld(path) do r
            @test tablenames(r) == tnames
            @test readcolumn(table(r, tnames[2]), "c")[end] == 1.0
        end
    end
end
