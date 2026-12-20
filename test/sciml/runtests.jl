# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# The SciML, ModelingToolkit and DataInterpolations extensions, in their own environment
# (test/sciml/Project.toml), so the main tests do not precompile ModelingToolkit:
#     julia --project=test/sciml -e 'using Pkg; Pkg.develop(path = "."); Pkg.instantiate()'
#     julia --project=test/sciml test/sciml/runtests.jl
# RECON_TEST_ONLY=solutions (or mtk, dyad) runs one file.

using ReconFormat
using Test
import Tables

const SCIML_TEST_FILES = ["test_solutions.jl", "test_mtk.jl", "test_dyad.jl"]

@testset "ReconFormat extensions" begin
    only = get(ENV, "RECON_TEST_ONLY", "")
    for file in SCIML_TEST_FILES
        if isempty(only) || file == "test_$(only).jl"
            include(file)
        end
    end
    @testset "extensions loaded" begin
        for ext in (:ReconFormatSciMLExt, :ReconFormatMTKExt, :ReconFormatDataInterpolationsExt)
            @test Base.get_extension(ReconFormat, ext) !== nothing
        end
    end
end
