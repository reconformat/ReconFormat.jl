# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# The Dyad hook (dyad.jl) without the SciML extensions: a stand-in DyadInterface package with
# Dyad's UUID is recognised, its spec read into fmeta "dyad", and the conversion of its solution
# is left to recondata's methods for solutions (here none: a MethodError). The conversion itself
# is tested with ModelingToolkit in test/sciml/test_dyad.jl.

const DYAD_STANDIN = mktempdir()
mkpath(joinpath(DYAD_STANDIN, "DyadInterface", "src"))
write(joinpath(DYAD_STANDIN, "DyadInterface", "Project.toml"), """
    name = "DyadInterface"
    uuid = "99806f68-afab-45ca-9d8c-ceff6bc61f54"
    version = "0.0.1"
    """)
write(joinpath(DYAD_STANDIN, "DyadInterface", "src", "DyadInterface.jl"), """
    module DyadInterface
    struct TransientAnalysisSpec
        name::String
        stop::Float64
        alg::Symbol
        model::Any
    end
    struct TransientAnalysisSolution{S}
        spec::TransientAnalysisSpec
        sol::S
    end
    struct NoSpecResult end
    rebuild_sol(r::TransientAnalysisSolution) = r.sol
    rebuild_sol(::NoSpecResult) = nothing
    end
    """)

@testset "Dyad hook" begin
    @test !ReconFormat.isdyadresult(1.0)            # DyadInterface not loaded yet
    @test ReconFormat.dyadinterface() === nothing
    push!(LOAD_PATH, DYAD_STANDIN)
    try
        @eval Main import DyadInterface
    finally
        pop!(LOAD_PATH)
    end
    DI = Main.DyadInterface
    @test ReconFormat.dyadinterface() === DI
    spec = Base.invokelatest(DI.TransientAnalysisSpec, "transient", 10.0, :Rodas5P, sin)
    result = Base.invokelatest(DI.TransientAnalysisSolution, spec, (t = [0.0, 1.0],))
    @test ReconFormat.isdyadresult(result)
    @test ReconFormat.isdyadresult(Base.invokelatest(DI.NoSpecResult))
    @test !ReconFormat.isdyadresult(spec)            # a DyadInterface type rebuild_sol does not take
    @test !ReconFormat.isdyadresult(spec.model)
    @test !ReconFormat.isdyadresult(1.0)

    m = ReconFormat.dyadmeta(result)
    @test collect(keys(m)) == ["analysis", "spec", "name", "stop", "alg"]
    @test m["analysis"] == "TransientAnalysisSolution"
    @test m["spec"] == "TransientAnalysisSpec"
    @test m["stop"] == 10.0
    @test m["alg"] == "Rodas5P"
    @test ReconFormat.dyadmeta(Base.invokelatest(DI.NoSpecResult)) == ReconDict("analysis" => "NoSpecResult")

    # The solution is converted by recondata's methods for solutions: none here
    if Base.get_extension(ReconFormat, :ReconFormatSciMLExt) === nothing
        @test_throws MethodError recondata(result)
        @test_throws MethodError recontable(result)
        @test_throws MethodError writerecon(joinpath(mktempdir(), "x.mld"), result)
    end
    @test_throws MethodError recondata(spec)
    @test_throws MethodError recontable(spec)
    # Not a Dyad result: writerecon takes it as a table, as before
    @test_throws ArgumentError writerecon(joinpath(mktempdir(), "x.mld"), spec)
end
