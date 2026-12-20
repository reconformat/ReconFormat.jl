# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Every recon-spec conformance fixture (test/fixtures, a verbatim copy of recon-spec's
# fixtures/ at 7e7793b), read as tools/check.py reads it, from a path and from bytes


const FIXTURES = joinpath(@__DIR__, "fixtures")

@testset "conformance fixtures" begin
    index = JSON.parse(read(joinpath(FIXTURES, "index.json"), String))["fixtures"]
    @test length(index) == 23
    for f in index
        @testset "$(f["name"])" begin
            path = joinpath(FIXTURES, f["file"])
            if get(f, "error", false)
                if get(f, "data_only", false)
                    # The header opens, the data is refused (7.4, 7.5)
                    openrecon(path) do r
                        @test r isa MeldReader
                        @test !isempty(tablenames(r))
                        t = r.tables[1]
                        @test !isempty(t.variables)
                        @test_throws UnsupportedCodecError readcolumn(t, t.variables[1])
                        @test_throws UnsupportedCodecError readcolumns(t)
                        for o in r.objects
                            @test_throws UnsupportedCodecError fields(o)
                        end
                        @test_throws UnsupportedCodecError dumpcanonical(r)
                    end
                else
                    @test caught(() -> openrecon(path)) isa ReconError
                end
                @test ReconFormat.dump_main([path]; out = IOBuffer(), err = IOBuffer()) == 1
                continue
            end
            for input in (path, read(path))
                text = openrecon(input) do r
                    if r isa Wall
                        @test (istruncated(r) || iscorrupt(r)) == f["truncated"]
                        @test iscorrupt(r) == get(f, "corrupt", false)
                    end
                    dumpcanonical(r)
                end
                actual = JSON.parse(text)
                if haskey(f, "expected")
                    expected = JSON.parse(read(joinpath(FIXTURES, f["expected"]), String))
                    @test jsonmatch(expected, actual)
                else
                    checks = JSON.parse(read(joinpath(FIXTURES, f["checks"]), String))
                    @test checksmatch(checks, actual)
                end
            end
            # recon-dump prints the same
            out = IOBuffer()
            @test ReconFormat.dump_main([path]; out, err = IOBuffer()) == 0
            @test String(take!(out)) == dumpcanonical(path)
        end
    end

    @testset "fullRobot.mld" begin
        openmeld(joinpath(FIXTURES, "legacy-pyrecon-py2-meld", "fullRobot.mld")) do r
            @test r.codec === :none
            t = r.tables[1]
            cols = readcolumns(t)
            @test length(cols) == length(t.variables)
            @test all(c -> length(c) == length(cols[1]), cols)
        end
    end
end
