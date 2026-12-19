# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using ReconFormat: writejson, dump_main
using ReconFormat.MsgPack: encode

json(x) = sprint(writejson, x)

@testset "canonical JSON" begin
    @testset "values" begin
        @test json(nothing) == "null"
        @test json(true) == "true" && json(false) == "false"
        @test json(typemax(Int64)) == "9223372036854775807"
        @test json(typemin(Int64)) == "-9223372036854775808"
        @test json(typemax(UInt64)) == "18446744073709551615"
        @test json(-Int128(typemin(Int64))) == "9223372036854775808"
        @test json(1.0) == "1.0"
        @test json(0.1) == "0.1"
        @test json(-0.0) == "-0.0"
        @test json(2.0^53) == "9.007199254740992e15"          # not read back as an integer
        @test json(1e300) == "1.0e300"
        @test json(5e-324) == "5.0e-324"
        @test json(Float32(0.1)) == "0.10000000149011612"      # widened, as the fixtures expect
        @test json(NaN) == "NaN" && json(Inf) == "Infinity" && json(-Inf) == "-Infinity"
        @test json("a\"b\\c\n\u01\u7f") == "\"a\\\"b\\\\c\\u000a\\u0001\u7f\""
        @test json("héllo ✓ 𝄞") == "\"héllo ✓ 𝄞\""
        @test json(UInt8[1, 255]) == "[1,255]"
        @test json(Any[1, "a", nothing, Any[]]) == "[1,\"a\",null,[]]"
        @test json(ReconDict()) == "{}"
        @test json(ReconDict("b" => 1, 2 => 3, true => 4, nothing => 5, 1.5 => 6)) ==
              "{\"b\":1,\"2\":3,\"true\":4,\"null\":5,\"1.5\":6}"
        @test_throws ArgumentError json(:symbol)
    end

    @testset "files" begin
        b = buildmeld(["T" => [("v", encode([NaN, -0.0, 2.0^60]), ReconDict()), ("i", encode([typemax(UInt64)]), ReconDict())]])
        r = openmeld(b)
        @test_throws ReconFormatError dumpcanonical(r)        # columns differ in length
        b = buildmeld(["T" => [("v", encode([NaN, -0.0, 2.0^60]), ReconDict())]]; fmeta = ReconDict("é" => "✓"))
        text = dumpcanonical(b)
        @test text == "{\"format\":\"meld\",\"metadata\":{\"é\":\"✓\"},\"tables\":{\"T\":{\"metadata\":{},\"variables\":" *
                      "{\"v\":{\"metadata\":{},\"values\":[NaN,-0.0,1.152921504606847e18]}}}},\"objects\":{}}\n"
        io = IOBuffer()
        dumpcanonical(io, openmeld(b))
        @test String(take!(io)) == text
    end

    @testset "recon-dump" begin
        out, err = IOBuffer(), IOBuffer()
        @test dump_main(String[]; out, err) == 2
        @test occursin("usage", String(take!(err)))
        @test dump_main(["a", "b"]; out, err) == 2
        @test dump_main(["--help"]; out, err) == 2
        e = IOBuffer()
        @test dump_main([tempname()]; out, err = e) == 1
        @test startswith(String(take!(e)), "recon-dump: ")
        path = tempname()
        b = buildwall(ReconDict("tabs" => ReconDict("T" => ReconDict("sigs" => ["a"]))), [ReconDict("T" => [1])])
        write(path, b[1:end-1])
        out, err = IOBuffer(), IOBuffer()
        @test dump_main([path]; out, err) == 0
        @test occursin("truncated", String(take!(err)))
        @test occursin("\"values\":[]", String(take!(out)))
        rm(path)
    end
end
