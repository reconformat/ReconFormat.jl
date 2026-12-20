# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using ReconFormat.MsgPack: encode, unpack_column, unpack

# An array of the given element encodings
arr(elements...) = vcat(0xdc, reinterpret(UInt8, [hton(UInt16(length(elements)))]), elements...)
el(hex) = hex2bytes(replace(hex, " " => ""))

@testset "msgpack columns" begin
    @testset "fixed-width fast paths" begin
        v = [1.5, -0.0, Inf, NaN, 1e300]
        col, next = unpack_column(encode(v))
        @test col isa Vector{Float64}
        @test isequal(col, v)
        @test next == length(encode(v)) + 1
        v32 = Float32[1.5, -2, NaN32]
        col, _ = unpack_column(encode(v32))
        @test col isa Vector{Float32}
        @test isequal(col, v32)
        b = arr(el("d3 0000000000000001"), el("d3 8000000000000000"), el("d3 7fffffffffffffff"))
        col, _ = unpack_column(b)
        @test col isa Vector{Int64}
        @test col == [1, typemin(Int64), typemax(Int64)]
        # A long column, every position (unaligned loads)
        big = randn(100_001)
        for shift in 0:3
            bytes = vcat(zeros(UInt8, shift), encode(big))
            col, next = unpack_column(bytes, shift + 1)
            @test col == big
            @test next == length(bytes) + 1
        end
        # In a view
        bytes = vcat(0x00, encode([1.0, 2.0]), 0x00)
        @test unpack_column(view(bytes, 2:length(bytes)), 1)[1] == [1.0, 2.0]
    end

    @testset "mixed formats" begin
        # Compact integers of every format
        b = arr(el("05"), el("ff"), el("cc ff"), el("cd ffff"), el("ce ffffffff"),
                el("cf 0000000000000007"), el("d0 80"), el("d1 8000"), el("d2 80000000"), el("d3 8000000000000000"))
        col, next = unpack_column(b)
        @test col isa Vector{Int64}
        @test col == [5, -1, 255, 65535, 2^32 - 1, 7, -128, -32768, -2^31, typemin(Int64)]
        @test next == length(b) + 1
        # uint 64 above typemax(Int64) with no negatives: UInt64
        b = arr(el("01"), el("cf ffffffffffffffff"))
        col, _ = unpack_column(b)
        @test col isa Vector{UInt64}
        @test col == [1, typemax(UInt64)]
        # ... with a negative: no integer type holds both
        b = arr(el("ff"), el("cf ffffffffffffffff"))
        col, _ = unpack_column(b)
        @test col isa Vector{Any}
        @test col == Any[-1, typemax(UInt64)]
        # Floats of both widths, and floats with integers: Float64 when exact
        b = arr(el("ca 3fc00000"), el("cb 3ff8000000000000"))
        col, _ = unpack_column(b)
        @test col isa Vector{Float64} && col == [1.5, 1.5]
        b = arr(el("01"), el("cb 3ff8000000000000"), el("ca 3fc00000"))
        col, _ = unpack_column(b)
        @test col isa Vector{Float64} && col == [1.0, 1.5, 1.5]
        # ... but not when an integer would lose digits
        b = arr(el("d3 7fffffffffffffff"), el("cb 3ff8000000000000"))
        col, _ = unpack_column(b)
        @test col isa Vector{Any}
        @test col[1] === typemax(Int64)
        b = arr(el("cf 0020000000000001"), el("cb 0000000000000000"))   # 2^53 + 1
        @test unpack_column(b)[1] isa Vector{Any}
        b = arr(el("cf 0020000000000000"), el("cb 0000000000000000"))   # 2^53
        @test unpack_column(b)[1] isa Vector{Float64}
        # A float 64 column with one other value
        b = arr(el("cb 3ff8000000000000"), el("01"))
        col, _ = unpack_column(b)
        @test col isa Vector{Float64} && col == [1.5, 1.0]
        # Booleans
        col, _ = unpack_column(encode([true, false, true]))
        @test col isa Vector{Bool} && col == [true, false, true]
        # Anything else is decoded as unpack does
        for v in (Any[1, nothing], Any[true, 1], Any["a", "b"], Any[1.5, "x"], Any[Any[1], Any[2]],
                  Any[UInt8[1]], Any[ReconDict("a" => 1)])
            col, _ = unpack_column(encode(v))
            @test col isa Vector{Any}
            @test isequal(col, v)
        end
        col, next = unpack_column([0x90])
        @test col == Any[] && col isa Vector{Any} && next == 2
        # One value is still a column
        @test unpack_column(encode([2.0]))[1] == [2.0]
    end

    @testset "agrees with unpack" begin
        corpus = ReconFormat.MsgPack.decode(read(joinpath(@__DIR__, "data", "msgpack_corpus.msgpack")))
        n = 0
        for (input, expected) in corpus
            expected === nothing && continue
            v, next = unpack(input)
            v isa Vector{Any} || continue
            col, cnext = unpack_column(input)
            n += 1
            @test cnext == next
            @test isequal(Any[x for x in col], v) || (eltype(col) == Float64 && all(isequal.(col, Float64.(v))))
        end
        @test n > 20
    end

    @testset "refused" begin
        @test errkind(() -> unpack_column([0x01])) == :type
        @test errkind(() -> unpack_column(ReconFormat.MsgPack.encode(ReconDict()))) == :type
        @test errkind(() -> unpack_column(UInt8[])) == :truncated
        @test errkind(() -> unpack_column(el("dd ffffffff cb"))) == :truncated
        @test errkind(() -> unpack_column(el("dc 00"))) == :truncated
        full = encode([1.5, 2.5, 3.5])
        for k in 1:length(full)-1
            @test errkind(() -> unpack_column(full[1:k])) == :truncated
        end
        full = encode([1, 300, -70000])
        for k in 1:length(full)-1
            @test errkind(() -> unpack_column(full[1:k])) == :truncated
        end
        @test errkind(() -> unpack_column(arr(el("01"), el("c1")))) == :invalid
        @test errkind(() -> unpack_column(arr(el("cb 3ff8000000000000"), el("d4 0000")))) == :ext
        @test_throws ArgumentError unpack_column([0x90], 0)
    end
end
