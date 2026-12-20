# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# ReconFormatSciMLExt and ReconFormatDataInterpolationsExt with solutions of plain problems:
# names from a SymbolCache, or none

using OrdinaryDiffEqTsit5: Tsit5
using SciMLBase: ODEProblem, ODEFunction, EnsembleProblem, EnsembleSerial, ContinuousCallback, solve
using SymbolicIndexingInterface: SymbolCache, getp
import DataInterpolations
import RecursiveArrayTools
using DataFrames: DataFrame, colmetadata

function lotka!(du, u, p, t)
    du[1] = p[1] * u[1] - u[1] * u[2]
    du[2] = u[1] * u[2] - p[2] * u[2]
    return nothing
end

# A copy of the problem starting from u0 = [i, 0.5]
remake_u0(p, i) = ODEProblem(p.f, [Float64(i), 0.5], p.tspan, p.p)

@testset "SciML solutions" begin
    sys = SymbolCache([Symbol("prey₊n"), Symbol("predator₊n")], [:a, :b], :t)
    prob = ODEProblem(ODEFunction(lotka!; sys), [1.0, 0.5], (0.0, 2.0), [1.5, 1.0])
    sol = solve(prob, Tsit5())

    d = recondata(sol)
    @test first.(d.tables) == ["solution"]
    t = recontable(sol)
    @test Tables.columnnames(t) == [:time, Symbol("prey.n"), Symbol("predator.n")]
    @test Tables.getcolumn(t, :time) == sol.t
    @test Tables.getcolumn(t, Symbol("prey.n")) == [u[1] for u in sol.u]
    df = DataFrame(t)
    @test colmetadata(df, Symbol("prey.n"), "symbol") == "prey₊n"
    @test colmetadata(df, Symbol("prey.n"), "component") == "prey"
    @test colmetadata(df, Symbol("prey.n"), "kind") == "unknown"
    @test colmetadata(df, :time, "desc") == "Time"
    @test first.(d.objects) == ["parameters"]
    @test last(d.objects[1]).fields == ReconDict("a" => 1.5, "b" => 1.0)
    @test d.metadata["generator"] == "ReconFormat.jl"
    @test d.metadata["retcode"] == "Success"
    @test d.metadata["alg"] == "Tsit5"
    @test d.metadata["problem"] == "ODEProblem"
    @test d.metadata["stats"]["naccept"] == sol.stats.naccept
    @test !haskey(d.metadata, "system")

    mktempdir() do dir
        for (file, kw) in (("a.mld", (;)), ("b.wll", (;)), ("c.mld", (compress = :gzip,)))
            path = joinpath(dir, file)
            @test writerecon(path, sol; metadata = Dict("run" => 1), kw...) == path
            openrecon(path) do r
                @test r.metadata["run"] == 1
                @test r.metadata["retcode"] == "Success"
                tt = table(r, "solution")
                @test tt.variables == ["time", "prey.n", "predator.n"]
                @test readcolumn(tt, "time") == sol.t
                @test readcolumn(tt, "predator.n") == sol[Symbol("predator₊n")]
                @test variablemetadata(tt, "predator.n")["component"] == "predator"
                @test fields(object(r, "parameters")) == ReconDict("a" => 1.5, "b" => 1.0)
            end
        end

        # Dense output at chosen times; options
        path = joinpath(dir, "dense.mld")
        ts = 0.0:0.25:2.0
        writerecon(path, sol; saveat = ts, name = "run", parameters = false, strip_prefix = "prey")
        openmeld(path) do r
            @test tablenames(r) == ["run"]
            @test isempty(objectnames(r))
            tt = table(r, "run")
            @test tt.variables == ["time", "n", "predator.n"]
            @test readcolumn(tt, "time") == collect(ts)
            @test readcolumn(tt, "n") ≈ sol(ts; idxs = 1).u
            @test !haskey(variablemetadata(tt, "n"), "component")
        end

        # Back: a DiffEqArray indexed by name, with the parameters
        A = todiffeqarray(joinpath(dir, "a.mld"))
        @test A isa RecursiveArrayTools.DiffEqArray
        @test A.t == sol.t
        @test A[Symbol("prey.n")] == sol[Symbol("prey₊n")]
        @test getp(A, :a)(A) == 1.5
        A2 = todiffeqarray(d)
        @test A2[Symbol("predator.n")] == sol[Symbol("predator₊n")]
        @test todiffeqarray(DataFrame(t))[Symbol("prey.n")] == sol[Symbol("prey₊n")]
        openrecon(joinpath(dir, "b.wll")) do r
            @test todiffeqarray(r; tablename = "solution").t == sol.t
            @test todiffeqarray(table(r, "solution"))[Symbol("prey.n")] == sol[Symbol("prey₊n")]
        end

        # Interpolants
        itp = interpolant(joinpath(dir, "a.mld"), "prey.n")
        @test itp isa DataInterpolations.LinearInterpolation
        @test itp(sol.t[3]) ≈ sol.u[3][1]
        itps = interpolants(d; kind = :cubic)
        @test collect(keys(itps)) == ["prey.n", "predator.n"]
        @test itps["predator.n"] isa DataInterpolations.CubicSpline
        @test itps["predator.n"](sol.t[4]) ≈ sol.u[4][2]
        @test_throws KeyError interpolant(d, "nope")
        @test_throws ArgumentError interpolant(d, "prey.n"; kind = :magic)
        for kind in (:constant, :quadratic, :akima, :pchip)
            @test interpolant(d, "prey.n"; kind)(sol.t[2]) ≈ sol.u[2][1]
        end
    end

    # No symbolic system: u[i], or u for a scalar state
    plain = solve(ODEProblem(lotka!, [1.0, 0.5], (0.0, 1.0), [1.5, 1.0]), Tsit5())
    pt = recontable(plain)
    @test Tables.columnnames(pt) == [:time, Symbol("u[1]"), Symbol("u[2]")]
    @test isempty(recondata(plain).objects)               # numbers without names
    scalar = solve(ODEProblem((u, p, t) -> -u, 1.0, (0.0, 1.0)), Tsit5())
    @test Tables.columnnames(recontable(scalar)) == [:time, :u]
    @test Tables.getcolumn(recontable(scalar), :u) == scalar.u

    # save_idxs: only the saved states
    saved = solve(prob, Tsit5(); save_idxs = [2])
    st = recontable(saved)
    @test Tables.columnnames(st) == [:time, Symbol("predator.n")]
    @test Tables.getcolumn(st, Symbol("predator.n")) == [u[1] for u in saved.u]

    # An ensemble: a table and parameters object per trajectory
    eprob = EnsembleProblem(prob; prob_func = (p, ctx) -> remake_u0(p, ctx.sim_id))
    esol = solve(eprob, Tsit5(), EnsembleSerial(); trajectories = 3)
    ed = recondata(esol)
    @test first.(ed.tables) == ["solution_1", "solution_2", "solution_3"]
    @test first.(ed.objects) == ["parameters_1", "parameters_2", "parameters_3"]
    @test ed.metadata["trajectories"] == 3
    @test Tables.getcolumn(last(ed.tables[2]), Symbol("prey.n"))[1] == 2.0
    mktempdir() do dir
        path = joinpath(dir, "ens.mld")
        writerecon(path, esol; compress = :gzip)
        openmeld(path) do r
            @test tablenames(r) == ["solution_1", "solution_2", "solution_3"]
            @test readcolumn(table(r, "solution_3"), "prey.n")[1] == 3.0
        end
    end

    # An event saved twice (before and after): the time is repeated; kept in the file and the
    # DiffEqArray, reduced to one for the interpolants
    fall!(du, u, p, t) = (du[1] = u[2]; du[2] = -9.81; nothing)
    bounce = ContinuousCallback((u, t, i) -> u[1], i -> (i.u[2] = -0.8 * i.u[2]))
    bprob = ODEProblem(ODEFunction(fall!; sys = SymbolCache([:h, :v], [], :t)), [1.0, 0.0], (0.0, 1.0))
    bsol = solve(bprob, Tsit5(); callback = bounce)
    i = findfirst(k -> bsol.t[k] == bsol.t[k+1], 1:length(bsol.t)-1)
    @test i !== nothing
    te = bsol.t[i]
    bt = recontable(bsol)
    @test count(==(te), Tables.getcolumn(bt, :time)) == 2
    @test todiffeqarray(bt).t == bsol.t
    @test interpolant(bt, "v")(te) ≈ bsol.u[i+1][2]                # after the bounce
    @test interpolant(bt, "v"; duplicates = :first)(te) ≈ bsol.u[i][2]
    @test_throws ArgumentError interpolant(bt, "v"; duplicates = :both)
end
