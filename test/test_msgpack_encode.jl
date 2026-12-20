# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using ReconFormat.MsgPack: encode, decode, unpack_column
using Random

# The first byte(s) of an encoding: its format
format(x) = encode(x)[1]

@testset "msgpack encode" begin
    @testset "integer boundaries" begin
        cases = [
            (0, "00"), (127, "7f"), (128, "cc80"), (255, "ccff"), (256, "cd0100"),
            (65535, "cdffff"), (65536, "ce00010000"), (2^32 - 1, "ceffffffff"),
            (2^32, "cf0000000100000000"), (typemax(Int64), "cf7fffffffffffffff"),
            (typemax(UInt64), "cfffffffffffffffff"),
            (-1, "ff"), (-32, "e0"), (-33, "d0df"), (-128, "d080"), (-129, "d1ff7f"),
            (-32768, "d18000"), (-32769, "d2ffff7fff"), (-2^31, "d280000000"),
            (-2^31 - 1, "d3ffffffff7fffffff"), (typemin(Int64), "d38000000000000000"),
        ]
        for (x, hex) in cases
            @test bytes2hex(encode(x)) == hex
            @test decode(encode(x)) == x
        end
        # Any integer type, by value
        @test encode(UInt8(5)) == encode(Int8(5)) == encode(Int128(5)) == encode(big(5)) == [0x05]
        @test encode(Int16(-200)) == encode(-200)
        @test encode(Int128(typemax(UInt64))) == encode(typemax(UInt64))
        @test_throws ArgumentError encode(Int128(typemax(UInt64)) + 1)
        @test_throws ArgumentError encode(Int128(typemin(Int64)) - 1)
        @test_throws ArgumentError encode(big(2)^70)
    end

    @testset "floats" begin
        @test bytes2hex(encode(1.5)) == "cb3ff8000000000000"
        @test bytes2hex(encode(1.5f0)) == "ca3fc00000"
        @test bytes2hex(encode(Float16(1.5))) == "ca3fc00000"
        # Float64 is never narrowed, nor written as an integer
        @test format(1.0) == 0xcb
        @test format(0.0) == 0xcb
        @test bytes2hex(encode(-0.0)) == "cb8000000000000000"
        @test bytes2hex(encode(Inf)) == "cb7ff0000000000000"
        @test bytes2hex(encode(-Inf32)) == "caff800000"
        @test reinterpret(UInt64, decode(encode(reinterpret(Float64, 0x7ff8000000000123)))) == 0x7ff8000000000123
        for x in (0.0, -0.0, Inf, -Inf, NaN, nextfloat(0.0), floatmax(Float64), 0.1, -0.0f0, NaN32, floatmin(Float32))
            @test decode(encode(x)) === x
        end
        @test_throws ArgumentError encode(big(1.5))
        @test_throws ArgumentError encode(π)
        @test_throws ArgumentError encode(1 // 2)
    end

    @testset "nil and booleans" begin
        @test encode(nothing) == [0xc0]
        @test encode(missing) == [0xc0]
        @test encode(true) == [0xc3]
        @test encode(false) == [0xc2]
    end

    @testset "strings" begin
        for (n, head) in ((0, "a0"), (31, "bf"), (32, "d920"), (255, "d9ff"), (256, "da0100"),
                          (65535, "daffff"), (65536, "db00010000"))
            s = "x"^n
            b = encode(s)
            @test bytes2hex(b[1:length(b)-n]) == head
            @test decode(b) == s
        end
        @test encode("é") == [0xa2, 0xc3, 0xa9]
        @test encode(:abc) == encode("abc")
        @test encode('é') == encode("é")
        @test encode(SubString("xabcx", 2, 4)) == encode("abc")
        for s in ("", "ascii", "é", "中文", "😀 emoji", "\0nul", "�")
            @test decode(encode(s)) == s
        end
        # Writers write valid UTF-8 only (CLARIFICATIONS 2.1.1)
        @test_throws ArgumentError encode("a\xffb")
    end

    @testset "bin" begin
        for (n, head) in ((0, "c400"), (255, "c4ff"), (256, "c50100"), (65535, "c5ffff"), (65536, "c600010000"))
            v = rand(UInt8, n)
            b = encode(v)
            @test bytes2hex(b[1:length(b)-n]) == head
            @test decode(b) == v
            @test decode(b) isa Vector{UInt8}
        end
        @test encode(view(UInt8[1, 2, 3], 2:3)) == [0xc4, 0x02, 0x02, 0x03]
        @test encode(codeunits("ab")) == [0xc4, 0x02, 0x61, 0x62]
    end

    @testset "arrays" begin
        for (n, head) in ((0, "90"), (15, "9f"), (16, "dc0010"), (65535, "dcffff"), (65536, "dd00010000"))
            v = zeros(Int, n)
            b = encode(v)
            @test bytes2hex(b[1:length(b)-n]) == head
            @test decode(b) == v
        end
        @test encode((1, "a")) == encode(Any[1, "a"])
        @test encode([1.0, 2.0]) == vcat(0x92, encode(1.0), encode(2.0))
        @test encode(Float32[1, 2]) == vcat(0x92, encode(1.0f0), encode(2.0f0))
        @test encode(view([1.0, 2.0, 3.0], 2:3)) == encode([2.0, 3.0])
        @test encode(1:3) == encode([1, 2, 3])
        @test encode([true, false]) == [0x92, 0xc3, 0xc2]
        @test_throws ArgumentError encode([1 2; 3 4])
        @test_throws ArgumentError encode(zeros(2, 2, 2))
    end

    @testset "maps" begin
        for (n, head) in ((0, "80"), (15, "8f"), (16, "de0010"))
            d = ReconDict(i => i for i in 1:n)
            b = encode(d)
            @test bytes2hex(b[1:1+(n > 15 ? 2 : 0)]) == head
            @test decode(b) == d
        end
        d = ReconDict("z" => 1, "a" => Any[1, nothing], "m" => ReconDict("x" => 1.5))
        @test collect(keys(decode(encode(d)))) == ["z", "a", "m"]
        @test encode((b = 1, a = "x")) == encode(ReconDict("b" => 1, "a" => "x"))
        @test decode(encode(Dict("k" => 1))) == ReconDict("k" => 1)
        @test encode(NamedTuple()) == [0x80]
    end

    @testset "unsupported" begin
        @test_throws ArgumentError encode(Some(1))
        @test_throws ArgumentError encode(r"x")
        @test_throws ArgumentError encode(1 + 2im)
        @test_throws ArgumentError encode([Some(1)])
        e = try encode(Some(1)) catch err; err end
        @test occursin("Some", sprint(showerror, e))
    end

    @testset "encode to a stream" begin
        io = IOBuffer()
        @test encode(io, 1) === io
        encode(io, "a")
        @test take!(io) == [0x01, 0xa1, 0x61]
    end

    @testset "round trips (property)" begin
        rng = Random.Xoshiro(20261219)
        scalar() = rand(rng, (
            () -> nothing, () -> rand(rng, Bool),
            () -> rand(rng, Int64), () -> rand(rng, -40:300), () -> rand(rng, (typemin(Int64), typemax(Int64), -33, -32, 127, 128, 255, 256, 65535, 65536)),
            () -> rand(rng, UInt64(2)^63:typemax(UInt64)),
            () -> randn(rng), () -> rand(rng, Float32), () -> rand(rng, (NaN, -0.0, Inf, -Inf, NaN32, -0.0f0)),
            () -> randstring(rng, rand(rng, 0:40)), () -> String(rand(rng, ('a', 'é', '中', '😀', '\0'), rand(rng, 0:10))),
            () -> rand(rng, UInt8, rand(rng, 0:20)),
        ))()
        function value(depth)
            r = rand(rng)
            if depth < 3 && r < 0.15
                return Any[value(depth + 1) for _ in 1:rand(rng, 0:(depth == 0 ? 20 : 5))]
            elseif depth < 3 && r < 0.3
                d = ReconDict()
                for _ in 1:rand(rng, 0:(depth == 0 ? 20 : 5))
                    d[rand(rng, (() -> randstring(rng, 3), () -> rand(rng, -5:5), () -> nothing))()] = value(depth + 1)
                end
                return d
            end
            return scalar()
        end
        # Same types and values: Int64 stays Int64, Float32 stays Float32, NaN is NaN
        same(a, b) = typeof(a) == typeof(b) && isequal(a, b) &&
            (!(a isa AbstractFloat) || reinterpret(Unsigned, a) == reinterpret(Unsigned, b))
        same(a::Vector{Any}, b) = b isa Vector{Any} && length(a) == length(b) && all(same.(a, b))
        same(a::ReconDict, b) = b isa ReconDict && length(a) == length(b) &&
            all(same(k1, k2) && same(v1, v2) for ((k1, v1), (k2, v2)) in zip(a, b))
        ok = 0
        n = 2000
        for _ in 1:n
            x = value(0)
            b = encode(x)
            ok += same(decode(b), x) && ReconFormat.MsgPack.skipvalue(b) == length(b) + 1
        end
        @test ok == n
        # Typed columns come back typed
        for v in (randn(rng, 100), rand(rng, Float32, 100), rand(rng, Int64, 100), rand(rng, -100:100, 100),
                  rand(rng, Bool, 100), rand(rng, UInt64(2)^63:typemax(UInt64), 50))
            col, next = unpack_column(encode(v))
            @test col == v
            @test eltype(col) == (eltype(v) <: Signed ? Int64 : eltype(v))
        end
    end
end
