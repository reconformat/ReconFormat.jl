# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using ReconFormat
using Test
import JSON
import Tables

include("helpers.jl")

# Each file is one testset. RECON_TEST_ONLY=name (without test_ and .jl) runs one file.
const TEST_FILES = [
    "test_version.jl",
    "test_dict.jl",
    "test_msgpack_decode.jl",
    "test_msgpack_encode.jl",
    "test_msgpack_column.jl",
    "test_transform.jl",
    "test_source.jl",
    "test_codec.jl",
    "test_meld.jl",
    "test_wall.jl",
    "test_tables.jl",
    "test_dump.jl",
    "test_fixtures.jl",
    "test_writers.jl",
    "test_rewrite.jl",
    "test_sink.jl",
    "test_data.jl",
    "test_dyad.jl",
    "test_url.jl",
    "test_quality.jl",
]

@testset "ReconFormat" begin
    only = get(ENV, "RECON_TEST_ONLY", "")
    for file in TEST_FILES
        if isempty(only) || file == "test_$(only).jl"
            include(file)
        end
    end
end
