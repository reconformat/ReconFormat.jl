# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

@testset "ReconDict" begin
    d = ReconDict()
    @test isempty(d)
    d["b"] = 1
    d["a"] = 2
    d["b"] = 3
    @test collect(d) == ["b" => 3, "a" => 2]
    @test d["a"] == 2
    @test_throws KeyError d["zz"]
    @test get(d, "zz", 0) == 0
    @test get(() -> 7, d, "zz") == 7
    @test haskey(d, "a") && !haskey(d, "zz")
    @test get!(d, "c", 4) == 4
    @test get!(() -> 5, d, "c") == 4
    @test collect(keys(d)) == ["b", "a", "c"]
    @test collect(values(d)) == [3, 2, 4]
    @test pop!(d, "a") == 2
    @test pop!(d, "a", :none) == :none
    @test_throws KeyError pop!(d, "a")
    @test collect(keys(delete!(d, "b"))) == ["c"]
    @test delete!(d, "nope") === d
    # Keys compared with isequal, as Dict and Python's dict
    e = ReconDict(1 => "int", 1.0 => "float", true => "bool")
    @test length(e) == 1 && e[1] == "bool" && first(keys(e)) === 1
    @test ReconDict("a" => 1, "b" => 2) == ReconDict("b" => 2, "a" => 1) == Dict("a" => 1, "b" => 2)
    @test ReconDict([("x", 1)]) == ReconDict("x" => 1)
    @test_throws ArgumentError ReconDict([1, 2])
    # Big maps use an index, and keep it right through deletes and replacements
    big = ReconDict()
    for i in 1:100
        big["k$i"] = i
    end
    big["k5"] = -5
    for i in 1:2:100
        delete!(big, "k$i")
    end
    @test length(big) == 50
    @test collect(keys(big)) == ["k$i" for i in 2:2:100]
    @test all(big["k$i"] == i for i in 2:2:100)
    @test !haskey(big, "k5")
    for i in 2:2:90
        delete!(big, "k$i")
    end
    @test collect(keys(big)) == ["k$i" for i in 92:2:100]
    big["new"] = 0
    @test big["new"] == 0 && length(big) == 6
    c = copy(big)
    c["k92"] = 1
    @test big["k92"] == 92
    @test empty!(c) === c && isempty(c)
    @test empty(big) isa ReconDict && isempty(empty(big))
    @test filter(p -> p.second > 95, big) == ReconDict("k96" => 96, "k98" => 98, "k100" => 100)
    @test occursin("ReconDict", repr(ReconDict("a" => 1)))
end
