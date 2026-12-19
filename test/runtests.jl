# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using ReconFormat
using Test

# Each file is one testset. RECON_TEST_ONLY=name (without test_ and .jl) runs one file.
const TEST_FILES = ["test_version.jl", "test_quality.jl"]

@testset "ReconFormat" begin
    only = get(ENV, "RECON_TEST_ONLY", "")
    for file in TEST_FILES
        if isempty(only) || file == "test_$(only).jl"
            include(file)
        end
    end
end
