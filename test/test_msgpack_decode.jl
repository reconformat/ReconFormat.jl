# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using ReconFormat: MsgPack
using ReconFormat.MsgPack: unpack, decode, skipvalue, encode

@testset "msgpack decode" begin
    @testset "scalars and their types" begin
        @test decode([0xc0]) === nothing
        @test decode([0xc2]) === false
        @test decode([0xc3]) === true
        @test decode([0x00]) === Int64(0)
        @test decode([0x7f]) === Int64(127)
        @test decode([0xe0]) === Int64(-32)
        @test decode([0xff]) === Int64(-1)
        @test decode(hexbytes("cc ff")) === Int64(255)
        @test decode(hexbytes("cd ffff")) === Int64(65535)
        @test decode(hexbytes("ce ffffffff")) === Int64(2^32 - 1)
        @test decode(hexbytes("cf 7fffffffffffffff")) === typemax(Int64)
        @test decode(hexbytes("cf 8000000000000000")) === UInt64(2)^63
        @test decode(hexbytes("cf ffffffffffffffff")) === typemax(UInt64)
        @test decode(hexbytes("cf 0000000000000005")) === Int64(5)
        @test decode(hexbytes("d0 80")) === Int64(-128)
        @test decode(hexbytes("d0 7f")) === Int64(127)
        @test decode(hexbytes("d1 8000")) === Int64(-32768)
        @test decode(hexbytes("d2 80000000")) === Int64(-2^31)
        @test decode(hexbytes("d3 8000000000000000")) === typemin(Int64)
        @test decode(hexbytes("d3 0000000000000001")) === Int64(1)
        @test decode(hexbytes("ca 3fc00000")) === 1.5f0
        @test decode(hexbytes("cb 3ff8000000000000")) === 1.5
        @test decode(hexbytes("cb 8000000000000000")) === -0.0
        @test decode(hexbytes("cb 7ff0000000000000")) === Inf
        @test decode(hexbytes("cb fff0000000000000")) === -Inf
        @test isnan(decode(hexbytes("cb 7ff8000000000000")))
        @test isnan(decode(hexbytes("ca 7fc00000")))
        # A NaN's payload survives
        @test reinterpret(UInt64, decode(hexbytes("cb 7ff8000000000123"))) == 0x7ff8000000000123
        @test decode(hexbytes("ca 80000000")) === -0.0f0
    end

    @testset "strings" begin
        @test decode([0xa0]) === ""
        @test decode(hexbytes("a3 616263")) == "abc"
        @test decode(hexbytes("d9 03 616263")) == "abc"
        @test decode(hexbytes("da 0003 616263")) == "abc"
        @test decode(hexbytes("db 00000003 616263")) == "abc"
        @test decode(vcat(0xa2, codeunits("é"))) == "é"
        @test decode(vcat(0xa4, codeunits("😀"))) == "😀"
        long = "x"^300
        @test decode(vcat(hexbytes("da 012c"), codeunits(long))) == long
        # Invalid UTF-8: one U+FFFD per maximal subpart, as Python's "replace"
        bad(bytes) = decode(vcat(UInt8(0xa0 | length(bytes)), bytes))
        @test bad([0x80]) == "�"
        @test bad([0x61, 0xff, 0x62]) == "a�b"
        @test bad([0xe2, 0x82]) == "�"                  # truncated sequence: one
        @test bad([0xe2, 0x82, 0x41]) == "�A"
        @test bad([0xed, 0xa0, 0x80]) == "���"  # a surrogate: three
        @test bad([0xc0, 0xaf]) == "��"            # overlong
        @test bad([0xf4, 0x90, 0x80, 0x80]) == "�"^4    # beyond U+10FFFF
        @test bad([0xf0, 0x9f, 0x98]) == "�"
        @test bad([0xf0, 0x9f, 0x98, 0x80]) == "😀"
        @test bad([0xf8, 0x88, 0x80, 0x80, 0x80]) == "�"^5
        @test bad([0xe9, 0x41]) == "�A"
        for s in (bad([0xed, 0xa0, 0x80]), bad([0xc3]))
            @test isvalid(s)
        end
    end

    @testset "bin" begin
        @test decode(hexbytes("c4 00")) == UInt8[]
        @test decode(hexbytes("c4 00")) isa Vector{UInt8}
        @test decode(hexbytes("c4 03 010203")) == UInt8[1, 2, 3]
        @test decode(hexbytes("c5 0002 0102")) == UInt8[1, 2]
        @test decode(hexbytes("c6 00000002 0102")) == UInt8[1, 2]
        # A copy, not a view of the input
        b = hexbytes("c4 01 07")
        v = decode(b)
        v[1] = 0x00
        @test b[3] == 0x07
    end

    @testset "arrays" begin
        @test decode([0x90]) == Any[]
        @test decode([0x90]) isa Vector{Any}
        @test decode(hexbytes("91 01")) == Any[1]   # a one-element array stays an array
        @test decode(hexbytes("dc 0002 01 c0")) == Any[1, nothing]
        @test decode(hexbytes("dd 00000001 a1 61")) == Any["a"]
        @test decode(hexbytes("92 91 01 90")) == Any[Any[1], Any[]]
    end

    @testset "maps" begin
        m = decode(hexbytes("82 a1 62 01 a1 61 02"))
        @test m isa ReconDict
        @test collect(keys(m)) == ["b", "a"]
        @test m["b"] == 1 && m["a"] == 2
        # A repeated key keeps its first position and its last value, as pyrecon's dict
        m = decode(hexbytes("83 a1 61 01 a1 62 02 a1 61 03"))
        @test collect(pairs(m)) == ["a" => 3, "b" => 2]
        # Keys of any type: 1 and true are one key, as in Python
        m = decode(hexbytes("83 01 a1 78 c3 a1 79 c0 c0"))
        @test length(m) == 2
        @test m[1] == "y"
        @test m[nothing] === nothing
        @test collect(keys(m))[1] === Int64(1)
        @test decode(hexbytes("de 0001 a1 6b 01")) == ReconDict("k" => 1)
        @test decode(hexbytes("df 00000001 a1 6b 01")) == ReconDict("k" => 1)
        @test decode([0x80]) == ReconDict()
        # Many entries (the index kicks in) with repeats
        n = 40
        bytes = vcat(hexbytes("de"), reinterpret(UInt8, [hton(UInt16(2n))]),
            reduce(vcat, [vcat(UInt8(i % n), UInt8(i)) for i in 0:2n-1]))
        m = decode(bytes)
        @test length(m) == n
        @test collect(keys(m)) == collect(0:n-1)
        @test all(m[i] == i + n for i in 0:n-1)
    end

    @testset "positions" begin
        b = hexbytes("01 a1 61 92 c3 c2 cb 3ff0000000000000")
        v, p = unpack(b)
        @test (v, p) == (1, 2)
        v, p = unpack(b, p)
        @test (v, p) == ("a", 4)
        v, p = unpack(b, p)
        @test (v, p) == (Any[true, false], 7)
        v, p = unpack(b, p)
        @test (v, p) == (1.0, 16)
        @test skipvalue(b) == 2
        @test skipvalue(b, 4) == 7
        @test skipvalue(b, 7) == 16
        @test_throws ArgumentError unpack(b, 0)
        # Views and other vectors, positions in their own indices
        w = view(vcat(0xff, b), 2:length(b)+1)
        @test unpack(w, 2) == ("a", 4)
        @test unpack(collect(codeunits(String(copy(b)))), 4) == (Any[true, false], 7)
        @test unpack(codeunits(String(copy(b))), 4) == (Any[true, false], 7)
        @test skipvalue(codeunits(String(copy(b))), 4) == 7
        @test decode(view(b, 7:15)) == 1.0
    end

    @testset "refused" begin
        # ext: recon defines none
        for code in [0xc7, 0xc8, 0xc9, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8]
            data = vcat(code, zeros(UInt8, 20))
            @test errkind(() -> decode(data)) == :ext
            @test errkind(() -> skipvalue(data)) == :ext
        end
        @test errkind(() -> decode([0xc1])) == :invalid
        @test errkind(() -> skipvalue([0xc1])) == :invalid
        @test errkind(() -> decode(UInt8[])) == :truncated
        @test errkind(() -> decode([0x01, 0x02])) == :trailing
        # Containers longer than the bytes left: refused before allocating
        for data in (hexbytes("dd ffffffff 00"), hexbytes("df ffffffff 0000"), hexbytes("dc ffff"),
                     hexbytes("db ffffffff 61"), hexbytes("c6 ffffffff"), hexbytes("9f"), hexbytes("8f 01"))
            @test errkind(() -> decode(data)) == :truncated
            @test errkind(() -> skipvalue(data)) == :truncated
        end
        @test (@allocated try decode(hexbytes("dd 7fffffff 00")) catch end) < 10_000
        # Every truncation of a value with every kind of element
        full = encode(ReconDict("a" => Any[1, -200, 70000, 2^40, 1.5, 1.5f0, "xyz", UInt8[1, 2], nothing, true],
            "b" => ReconDict("c" => "d"), 1 => "x"^40))
        @test decode(full) isa ReconDict
        for k in 0:length(full)-1
            @test errkind(() -> decode(full[1:k])) == :truncated
            @test errkind(() -> skipvalue(full[1:k])) == :truncated
        end
        e = caught(() -> decode([0xc1]))
        @test occursin("0xc1", sprint(showerror, e))
    end

    @testset "agrees with Python msgpack (corpus)" begin
        corpus = decode(read(joinpath(@__DIR__, "data", "msgpack_corpus.msgpack")))
        @test length(corpus) > 500
        agreed = 0
        for (input, expected) in corpus
            if expected === nothing
                ok = caught(() -> decode(input)) isa ReconFormatError
            else
                value = decode(input)
                ok = encode(widen32(value)) == expected && skipvalue(input) == length(input) + 1
            end
            ok || @info "corpus case differs" bytes2hex(input) expected
            agreed += ok
        end
        @test agreed == length(corpus)
    end
end
