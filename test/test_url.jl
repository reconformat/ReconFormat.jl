# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Needs a server: RECON_TEST_HTTP is its base URL, serving test/http_server.py's modes over a
# folder holding data.bin (bytes (7i + 3) mod 251 for i = 0..199999), small.bin ("0123456789")
# and empty.bin, and a copy of test/fixtures under fixtures/. CI starts one; without it these
# tests are skipped.

const HTTP_BASE = get(ENV, "RECON_TEST_HTTP", "")

@testset "URL sources" begin
    if isempty(HTTP_BASE)
        # CI always serves them: a missing server there is a failure, not a skip
        @test get(ENV, "GITHUB_ACTIONS", "") != "true"
        @info "RECON_TEST_HTTP is not set: URL tests skipped"
        @test_skip false
    else
        data = UInt8[(7i + 3) % 251 for i in 0:199_999]
        small = Vector{UInt8}("0123456789")
        url(mode, name) = "$HTTP_BASE/$mode/$name"

        @testset "Range honoured" begin
            src = URLSource(url("range", "data.bin"))
            @test read(src, 10, 5) == data[11:15]
            @test src.requests == 1                       # the prefetch: bytes 0-65535
            @test read(src, 60_000, 5_000) == data[60_001:65_000]
            @test src.requests == 1
            @test sourcesize(src) == length(data)          # from Content-Range
            @test read(src, 150_000, 100) == data[150_001:150_100]
            @test src.requests == 2                       # one range request, not the file
            @test read(src, 199_990, 100) == data[199_991:end]
            @test read(src, 200_000, 1) == UInt8[]
            @test read(src, 300_000, 1) == UInt8[]
            @test readexactly(src, 100_000, 3) == data[100_001:100_003]
            @test errkind(() -> readexactly(src, 199_999, 2)) == :truncated
            check_source(URLSource(url("range", "data.bin")), data)
            check_source(URLSource(url("range", "small.bin")), small)
            check_source(URLSource(url("range", "data.bin"); prefetch = 0), data)
            # Without a prefetch: one request per read
            src = URLSource(url("range", "data.bin"); prefetch = 0)
            @test read(src, 5, 2) == data[6:7]
            @test read(src, 5, 2) == data[6:7]
            @test src.requests == 2
        end

        @testset "small and empty files" begin
            src = URLSource(url("range", "small.bin"))
            @test read(src, 0, 4) == small[1:4]
            @test read(src, 8, 100) == small[9:10]
            @test read(src, 10, 1) == UInt8[]
            @test src.requests == 1
            @test sourcesize(src) == 10
            src = URLSource(url("range", "empty.bin"))
            @test read(src, 0, 10) == UInt8[]             # 416: the end of the file
            @test sourcesize(src) == 0
            src = URLSource(url("range", "small.bin"); prefetch = 0)
            @test read(src, 20, 5) == UInt8[]             # 416 past the end
            @test sourcesize(src) == 10
            @test sourcesize(URLSource(url("range", "data.bin"); prefetch = 0)) == length(data)   # HEAD
        end

        @testset "Range ignored" begin
            src = URLSource(url("norange", "data.bin"))
            @test read(src, 100_000, 10) == data[100_001:100_010]
            @test src.requests == 1                       # the whole file, kept
            @test read(src, 5, 5) == data[6:10]
            @test read(src, 199_995, 50) == data[199_996:end]
            @test src.requests == 1
            @test sourcesize(src) == length(data)
            check_source(URLSource(url("norange", "small.bin")), small)
            check_source(URLSource(url("norange", "data.bin"); prefetch = 0), data)
        end

        @testset "short answers" begin
            src = URLSource(url("short", "data.bin"); prefetch = 0)
            @test read(src, 10, 5000) == data[11:5010]    # completed with more requests
            @test src.requests == 5
            check_source(URLSource(url("short", "small.bin")), small)
            src = URLSource(url("nototal", "data.bin"); prefetch = 0)
            @test read(src, 199_990, 100) == data[199_991:end]
            @test read(src, 7, 3) == data[8:10]
            check_source(URLSource(url("nototal", "small.bin")), small)
        end

        @testset "failures" begin
            src = URLSource(url("changing", "data.bin"); prefetch = 0)
            @test read(src, 0, 2) == data[1:2]
            e = caught(() -> read(src, 2, 2))
            @test e isa SourceChangedError
            @test e.before != e.after
            e = caught(() -> read(URLSource(url("status", "404")), 0, 1))
            @test e isa HttpError && e.status == 404
            e = caught(() -> read(URLSource(url("status", "500"); prefetch = 0), 3, 1))
            @test e isa HttpError && e.status == 500
            @test errkind(() -> read(URLSource(url("badrange", "data.bin"); prefetch = 0), 10, 5)) == :range
            @test sourcesize(URLSource(url("status", "404"); prefetch = 0)) === nothing
            # Headers are sent (the server ignores them)
            src = URLSource(url("range", "small.bin"); headers = ["Authorization" => "Bearer x"])
            @test read(src, 0, 10) == small
        end

        # The readers over HTTP: CI serves test/fixtures under fixtures/
        @testset "readers" begin
            fixture(name) = joinpath(@__DIR__, "fixtures", name)
            expected(name) = JSON.parse(read(fixture(name * "/expected.json"), String))
            for (name, file) in [("meld-gzip-shuffle", "shuffle.mld"), ("meld-compressed", "compressed.mld"),
                ("meld-float64", "float64.mld"), ("wall-full", "full.wll"), ("wall-truncated-entry", "truncated-entry.wll")]
                for mode in ("range", "norange", "short")
                    u = url(mode, "fixtures/$name/$file")
                    @test jsonmatch(expected(name), JSON.parse(dumpcanonical(u)))
                end
            end
            # A meld costs a request for the header (two when it is larger than the 64 KiB
            # prefetch) and one per run of neighbouring columns
            r = openmeld(url("range", "fixtures/legacy-pyrecon-py2-meld/fullRobot.mld"))
            opened = r.source.requests
            @test opened <= 2
            t = r.tables[1]
            cols = readcolumns(t)
            @test length(cols) == length(t.variables)
            @test r.source.requests - opened == 1
            close(r)
            @test openrecon(w -> istruncated(w), url("range", "fixtures/wall-truncated-entry/truncated-entry.wll"))
            @test_throws HttpError openmeld(url("status", "404"))
            @test errkind(() -> openrecon(url("range", "fixtures/error-bad-identifier/bad-identifier.mld"))) == :identifier
        end
    end
end
