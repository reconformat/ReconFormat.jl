# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

@testset "byte sources" begin
    data = UInt8[(7i + 3) % 251 for i in 0:9999]

    @testset "bytes" begin
        src = bytesource(data)
        @test src isa BytesSource
        check_source(src, data)
        @test bytesource(src) === src
        check_source(BytesSource(view(vcat(0x00, data), 2:length(data)+1)), data)
        check_source(BytesSource(codeunits(String(copy(data)))), data)
        empty = BytesSource(UInt8[])
        @test sourcesize(empty) == 0
        @test read(empty, 0, 5) == UInt8[]
    end

    @testset "IO" begin
        io = IOBuffer(copy(data))
        src = bytesource(io)
        @test src isa IOSource
        check_source(src, data)
        close(src)
        @test isopen(io)   # not ours to close
        src = IOSource(io; own = true)
        close(src)
        @test !isopen(io)
    end

    @testset "files" begin
        mktempdir() do dir
            path = joinpath(dir, "data.bin")
            write(path, data)
            src = bytesource(path)
            @test src isa IOSource
            check_source(src, data)
            # A file being written grows: the size is asked again
            open(path, "a") do io
                write(io, UInt8[1, 2, 3])
            end
            @test sourcesize(src) == length(data) + 3
            @test read(src, length(data), 10) == UInt8[1, 2, 3]
            close(src)
            @test !isopen(src.io)
            emptyfile = joinpath(dir, "empty.bin")
            touch(emptyfile)
            @test sourcesize(bytesource(emptyfile; mmap = true)) == 0
            bytesource(emptyfile) do s
                @test sourcesize(s) == 0
                @test read(s, 0, 4) == UInt8[]
            end
            got = bytesource(s -> read(s, 0, 2), path)
            @test got == data[1:2]
            @test_throws SystemError bytesource(joinpath(dir, "missing.bin"))
            @test_throws ArgumentError bytesource(path; prefetch = 0)
        end
        # Memory-mapped: a file in the repository, since Windows cannot delete a mapped file
        # until the mapping is garbage-collected
        path = joinpath(@__DIR__, "data", "msgpack_corpus.msgpack")
        m = bytesource(path; mmap = true)
        @test m isa BytesSource
        check_source(m, read(path))
    end

    @testset "tasks share a source" begin
        src = bytesource(IOBuffer(copy(data)))
        results = fetch.([Threads.@spawn read(src, k * 100, 100) for k in 0:49])
        @test all(results[k+1] == data[k*100+1:k*100+100] for k in 0:49)
    end

    @testset "URL arguments" begin
        @test bytesource("https://example.invalid/x.mld") isa URLSource
        @test bytesource("HTTP://example.invalid/x.mld"; prefetch = 0) isa URLSource
        @test_throws ArgumentError URLSource("ftp://example.invalid/x")
        @test_throws ArgumentError URLSource("https://example.invalid/x"; prefetch = -1)
        @test_throws ArgumentError bytesource("https://example.invalid/x"; mmap = true)
        @test occursin("example.invalid", repr(URLSource("https://example.invalid/x")))
        # No server: an HttpError with status 0, not a crash
        src = URLSource("http://127.0.0.1:9/nothing"; timeout = 5)
        e = caught(() -> read(src, 0, 1))
        @test e isa HttpError && e.status == 0
        @test occursin("127.0.0.1", sprint(showerror, e))
    end

    @testset "errors print" begin
        @test sprint(showerror, ReconFormatError(:truncated, "x")) == "ReconFormatError (truncated): x"
        @test occursin("HTTP 404", sprint(showerror, HttpError(404, "http://h/x", "")))
        @test occursin("changed", sprint(showerror, SourceChangedError("http://h/x", "\"a\"", "\"b\"")))
        @test SourceChangedError("u", "a", "b") isa ReconError
    end
end
