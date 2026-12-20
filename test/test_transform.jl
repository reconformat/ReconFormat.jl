# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using Random

@testset "transforms" begin
    @testset "parse" begin
        @test parse_transform(nothing) === nothing
        @test parse_transform("") === nothing
        @test parse_transform("   ") === nothing
        @test parse_transform("inv") === InvTransform()
        @test parse_transform(" inv ") === InvTransform()
        @test parse_transform("aff(2,3)") === AffTransform(2.0, 3.0)
        @test parse_transform("aff(-1.5e-3,+.5)") === AffTransform(-1.5e-3, 0.5)
        # U+0020 is ignored anywhere (8.1.1)
        @test parse_transform(" a f f ( 1 . 5 , - 2 e 1 ) ") === AffTransform(1.5, -20.0)
        @test parse_transform(SubString("xaff(1,2)", 2)) === AffTransform(1.0, 2.0)
        for (text, value) in [("1", 1.0), ("1.", 1.0), (".5", 0.5), ("-0", -0.0), ("+2", 2.0), ("1e3", 1e3),
                              ("1E+3", 1e3), ("2.5e-3", 2.5e-3), ("0.1", 0.1), ("1e400", Inf),
                              ("-1e400", -Inf), ("1e-400", 0.0), ("-1e-400", -0.0), ("2e-324", 0.0),
                              ("3e-324", 5e-324), ("0e999999", 0.0), ("1.7976931348623159e308", Inf),
                              ("123456789012345678901234567890", 1.2345678901234568e29),
                              ("4.9406564584124654e-324", 5e-324)]
            t = parse_transform("aff($text,0)")
            @test t isa AffTransform && t.scale === value
        end
        bad = ["INV", "Inv", "neg", "aff", "aff()", "aff(1)", "aff(1,2,3)", "aff(1;2)", "aff(1,2",
               "aff 1,2", "aff(a,b)", "aff(inf,0)", "aff(nan,0)", "aff(1,0x10)", "aff(1e,2)", "aff(.,2)",
               "aff(1,2)x", "xinv", "aff(1,,2)", "aff(--1,2)", "aff(1,2)inv", "aff(1,5,0)", "aff(1, 2 )(",
               "aff(1 ,2)aff(1,2)", "aff(1,\t2)", "inv\n", "aff(1,2)\n", "aff(1,2 )", "aff(1,2.0.0)",
               "aff(١,2)", "aff(1_0,2)", "aff(0x1p3,0)", "aff(1,2)\0", "inv inv"]
        for text in bad
            @test_throws InvalidTransformError parse_transform(text)
        end
        e = caught(() -> parse_transform("neg"))
        @test e.text == "neg"
        @test occursin("\"neg\"", sprint(showerror, e))
        @test e isa ReconError
    end

    @testset "apply to values (8.2)" begin
        inv, aff = InvTransform(), AffTransform(2.0, 3.0)
        @test apply_transform(inv, 1.5) === -1.5
        @test apply_transform(inv, 1.5f0) === -1.5f0
        @test apply_transform(inv, 0.0) === -0.0
        @test apply_transform(aff, 1.5) === 6.0
        @test apply_transform(aff, 1.5f0) === 6.0
        @test apply_transform(aff, Int64(2)) === 7.0
        @test apply_transform(inv, Int64(2)) === Int64(-2)
        @test apply_transform(inv, Int32(2)) === Int64(-2)
        # Integers negate exactly: Int128 where Int64 cannot hold the result
        @test apply_transform(inv, typemin(Int64)) === Int128(2)^63
        @test apply_transform(inv, typemax(Int64)) === -typemax(Int64)
        @test apply_transform(inv, UInt64(2)^63) === typemin(Int64)
        @test apply_transform(inv, typemax(UInt64)) === -Int128(typemax(UInt64))
        @test apply_transform(inv, UInt64(5)) === Int64(-5)
        # Booleans are not numbers (8.2.3)
        @test apply_transform(inv, true) === false
        @test apply_transform(aff, true) === true
        # Anything else is unchanged
        for x in ("s", nothing, ReconDict("a" => 1))
            @test apply_transform(inv, x) === x
            @test apply_transform(aff, x) === x
        end
        @test apply_transform(nothing, 1) === 1
        # Multiply, then add, in double precision and unfused (8.2.1, 8.2.2)
        t = AffTransform(0.1, 0.2)
        @test apply_transform(t, 3.0) === 3.0 * 0.1 + 0.2
        @test apply_transform(t, 3.0) != fma(3.0, 0.1, 0.2) || 3.0 * 0.1 + 0.2 == fma(3.0, 0.1, 0.2)
        @test apply_transform(AffTransform(1.0, 1.0), Int64(2)^53 + 1) === Float64(2^53 + 1) + 1.0
        @test apply_transform(AffTransform(1 / 3, 0.0), 0.1f0) === Float64(0.1f0) * (1 / 3)
    end

    @testset "apply to columns" begin
        inv, aff = InvTransform(), AffTransform(10.0, 1.0)
        @test apply_transform(aff, [1.0, 2.0]) == [11.0, 21.0]
        @test apply_transform(aff, Float32[1, 2]) isa Vector{Float64}
        @test apply_transform(inv, Float32[1, 2]) == Float32[-1, -2]
        @test apply_transform(inv, Float32[1, 2]) isa Vector{Float32}
        @test apply_transform(inv, [1.0, -0.0]) == [-1.0, 0.0]
        @test apply_transform(aff, [1, 2]) == [11.0, 21.0]
        @test apply_transform(inv, [1, -2]) == [-1, 2]
        @test apply_transform(inv, [1, -2]) isa Vector{Int64}
        @test apply_transform(inv, Int32[4, 5]) isa Vector{Int64}
        @test apply_transform(inv, [typemin(Int64), 1]) == Int128[Int128(2)^63, -1]
        @test apply_transform(inv, [typemin(Int64), 1]) isa Vector{Int128}
        @test apply_transform(inv, UInt64[UInt64(2)^63, 5]) == [typemin(Int64), -5]
        @test apply_transform(inv, UInt64[typemax(UInt64)]) == [-Int128(typemax(UInt64))]
        @test apply_transform(inv, [true, false]) == [false, true]
        # A vector argument is a column, bytes too; inside a Vector{Any} column a vector is a value
        @test apply_transform(inv, UInt8[1, 2]) == [-1, -2]
        @test apply_transform(aff, [true, false]) == [true, false]
        mixed = Any[1, 2.5, true, "s", nothing, UInt8[1], Any[1]]
        out = apply_transform(aff, mixed)
        @test out isa Vector{Any}
        @test isequal(out, Any[11.0, 26.0, true, "s", nothing, UInt8[1], Any[1]])
        @test isequal(apply_transform(inv, mixed), Any[-1, -2.5, false, "s", nothing, UInt8[1], Any[1]])
        v = [1.0]
        @test apply_transform(nothing, v) === v
        @test apply_transform(aff, Float64[]) == Float64[]
    end

    @testset "to text" begin
        @test transform_string(InvTransform()) == "inv"
        @test transform_string(AffTransform(2, 3)) == "aff(2.0,3.0)"
        @test transform_string(AffTransform(0.1, 1e21)) == "aff(0.1,1.0e21)"
        @test_throws ArgumentError transform_string(AffTransform(Inf, 0))
        @test_throws ArgumentError transform_string(AffTransform(1, NaN))
        # Shortest text that reads back exactly, within the grammar
        rng = Random.Xoshiro(8)
        values = vcat([0.0, -0.0, 1.0, -1.0, 0.1, 1 / 3, 5e-324, floatmax(Float64), -floatmin(Float64),
                       1e16, 1e-5, 123456.789, 2.0^60], randn(rng, 200) .* 10.0 .^ rand(rng, -300:300, 200))
        for s in values, o in (0.0, -2.5)
            t = AffTransform(s, o)
            text = transform_string(t)
            @test parse_transform(text) === t
            @test length(string(s)) <= 26
        end
    end
end
