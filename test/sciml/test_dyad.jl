# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Dyad analysis results (L6), without Dyad: a model written as Dyad 3.6 generates
# ModelingToolkit code, and a stand-in DyadInterface package (same name and UUID, so the
# run-time check recognises it) whose result type wraps the solution as rebuild_sol returns it

using ModelingToolkit
using OrdinaryDiffEqTsit5: Tsit5

const tD = ModelingToolkit.t_nounits
const DD = ModelingToolkit.D_nounits

# Override keys of a subcomponent: "integrator1.k" → "k" for integrator1
suboverrides(o::Dict{String,Any}, sub::String) =
    Dict{String,Any}(k[length(sub)+2:end] => v for (k, v) in o if startswith(k, sub * "."))

# As Dyad generates a component: keyword parameters, __overrides by dotted path, descriptions
# from doc strings, outputs, bounds, initial conditions; no units (Dyad keeps them in docstrings)
@component function Integrator(; name, k = 1.0, x0 = 0.0, __overrides = Dict{String,Any}())
    params = @parameters begin
        k = get(__overrides, "k", k), [description = "Gain", bounds = (0.0, Inf)]
    end
    vars = @variables begin
        x(tD), [description = "Integrated value"]
        u(tD), [input = true]
        y(tD), [output = true]
    end
    eqs = [DD(x) ~ k * u, y ~ x]
    return System(eqs, tD, vars, params; name,
        initial_conditions = Dict(x => get(__overrides, "x0", x0)))
end

@component function World(; name, rate = 2.0, __overrides = Dict{String,Any}())
    @named integrator1 = Integrator(; k = rate, __overrides = suboverrides(__overrides, "integrator1"))
    return System([integrator1.u ~ 1.0], tD, [], []; systems = [integrator1], name)
end

# The stand-in DyadInterface, written as a package so that it is loaded with Dyad's UUID
const MOCKDIR = mktempdir()
mkpath(joinpath(MOCKDIR, "DyadInterface", "src"))
write(joinpath(MOCKDIR, "DyadInterface", "Project.toml"), """
    name = "DyadInterface"
    uuid = "99806f68-afab-45ca-9d8c-ceff6bc61f54"
    version = "0.0.1"
    """)
write(joinpath(MOCKDIR, "DyadInterface", "src", "DyadInterface.jl"), """
    module DyadInterface
    abstract type AbstractAnalysisSolution end
    struct TransientAnalysisSpec
        name::String
        alg::String
        start::Float64
        stop::Float64
        abstol::Float64
        reltol::Float64
        model::Any
    end
    struct TransientAnalysisSolution{S} <: AbstractAnalysisSolution
        spec::TransientAnalysisSpec
        sol::S
    end
    rebuild_sol(r::TransientAnalysisSolution) = r.sol
    end
    """)
push!(LOAD_PATH, MOCKDIR)
@eval Main using DyadInterface

# A type of the same name elsewhere is not Dyad's
module NotDyad
struct TransientAnalysisSolution
    sol::Any
end
end

@testset "Dyad" begin
    DI = Main.DyadInterface
    @test Base.PkgId(DI) == ReconFormat.DYADINTERFACE
    # As a TransientAnalysis does: the model is a subsystem of the analysis' system
    @named model = World(; __overrides = Dict{String,Any}("integrator1.x0" => 0.5))
    @named sys = System(Equation[], tD; systems = [model])
    csys = mtkcompile(sys)
    sol = solve(ODEProblem(csys, [], (0.0, 1.0)), Tsit5())
    spec = Base.invokelatest(DI.TransientAnalysisSpec, "transient", "Tsit5", 0.0, 1.0, 1.0e-6, 1.0e-3, model)
    result = Base.invokelatest(DI.TransientAnalysisSolution, spec, sol)
    @test ReconFormat.isdyadresult(result)
    @test !ReconFormat.isdyadresult(sol)
    @test !ReconFormat.isdyadresult(NotDyad.TransientAnalysisSolution(sol))

    d = recondata(result)
    t = last(d.tables[1])
    names = String.(Tables.columnnames(t))
    @test "integrator1.x" in names                # the analysis' "model." prefix removed
    @test "integrator1.y" in names
    @test Tables.getcolumn(t, Symbol("integrator1.x")) ≈ sol[csys.model.integrator1.x]
    @test Tables.getcolumn(t, Symbol("integrator1.x"))[1] ≈ 0.5   # the override
    m = ReconFormat.datacolumn(t, "integrator1.x").metadata
    @test m["desc"] == "Integrated value"
    @test m["component"] == "integrator1"
    @test m["symbol"] == "model₊integrator1₊x"
    @test ReconFormat.datacolumn(t, "integrator1.y").metadata["causality"] == "output"
    @test last(d.objects[1]).fields["integrator1.k"] == 2.0
    dy = d.metadata["dyad"]
    @test dy["analysis"] == "TransientAnalysisSolution"
    @test dy["spec"] == "TransientAnalysisSpec"
    @test dy["stop"] == 1.0
    @test dy["alg"] == "Tsit5"
    @test dy["abstol"] == 1.0e-6
    @test !haskey(dy, "model")
    @test d.metadata["generator"] == "ReconFormat.jl"
    @test recontable(result; strip_prefix = nothing) isa ReconDataTable
    # :common strips every component all names share: here model.integrator1
    @test "x" in String.(Tables.columnnames(recontable(result; strip_prefix = :common)))
    @test "model.integrator1.x" in String.(Tables.columnnames(recontable(result; strip_prefix = nothing)))

    # Units given by name (Dyad does not attach them to the ModelingToolkit variables)
    units = Dict("integrator1.x" => "m", "integrator1.k" => "1/s")
    mktempdir() do dir
        for file in ("dyad.mld", "dyad.wll")
            path = joinpath(dir, file)
            @test writerecon(path, result; units, compress = file == "dyad.mld" ? :gzip : :none) == path
            openrecon(path) do r
                tt = table(r, "solution")
                @test variablemetadata(tt, "integrator1.x")["units"] == "m"
                @test object(r, "parameters").metadata["units"]["integrator1.k"] == "1/s"
                @test r.metadata["dyad"]["analysis"] == "TransientAnalysisSolution"
                @test readcolumn(tt, "integrator1.x") ≈ sol[csys.model.integrator1.x]
            end
        end
        # The documented path without the hook: the solution itself
        path = joinpath(dir, "sol.mld")
        writerecon(path, Base.invokelatest(DI.rebuild_sol, result); strip_prefix = "model")
        openmeld(path) do r
            @test "integrator1.x" in table(r, "solution").variables
            @test !haskey(r.metadata, "dyad")
        end
    end
    @test_throws MethodError recondata(NotDyad.TransientAnalysisSolution(sol))
end
