# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using Aqua
using JET

@testset "quality" begin
    @testset "Aqua" begin
        Aqua.test_all(ReconFormat)
    end
    @testset "JET" begin
        # Only this package's own code is analysed: reports from Base or dependencies are not ours
        JET.test_package(ReconFormat; target_modules = (ReconFormat,))
    end
end
