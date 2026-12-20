# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

@testset "version" begin
    v = ReconFormat.version()
    @test v isa VersionNumber
    @test v == pkgversion(ReconFormat)
    @test v >= v"0.1.0-"
end
