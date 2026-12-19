# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Shared by the test files

hexbytes(s) = hex2bytes(replace(s, " " => ""))

# The error a call throws, for checking its kind
function caught(f)
    try
        f()
    catch e
        return e
    end
    return nothing
end
errkind(f) = (e = caught(f); e isa ReconFormatError ? e.kind : e)

# Float32 widened to Float64 everywhere in a decoded value (Python has one float type)
widen32(x) = x
widen32(x::Float32) = Float64(x)
widen32(v::Vector{Any}) = Any[widen32(x) for x in v]
widen32(d::ReconDict) = ReconDict(widen32(k) => widen32(v) for (k, v) in d)

# The contract every source keeps, checked against bytes it should hold
function check_source(src, data::Vector{UInt8})
    n = length(data)
    @test sourcesize(src) == n
    @test read(src, 0, n) == data
    @test read(src, 0, 0) == UInt8[]
    @test read(src, 3, 4) == data[4:7]
    @test read(src, n - 2, 10) == data[n-1:n]     # short only at the end
    @test read(src, n, 1) == UInt8[]
    @test read(src, n + 100, 5) == UInt8[]
    @test read(src, 0, typemax(Int64)) == data
    @test read(src, Int32(1), UInt8(2)) == data[2:3]
    @test read(src, 1, 1) isa Vector{UInt8}
    @test readexactly(src, 2, 3) == data[3:5]
    @test errkind(() -> readexactly(src, n - 2, 3)) == :truncated
    @test_throws ArgumentError read(src, -1, 1)
    @test_throws ArgumentError read(src, 0, -1)
    @test_throws ArgumentError read(src, typemax(Int64), 2)
    # The caller may change what it gets
    b = read(src, 0, 2)
    b[1] = ~b[1]
    @test read(src, 0, 1) == data[1:1]
end
