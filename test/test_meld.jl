# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using ReconFormat.MsgPack: encode

const NOEXTRA = ReconDict()

@testset "meld reader" begin
    time = encode([0.0, 0.5, 1.0])
    x = encode([1.0, 2.0, 3.0])
    n = encode([1, 2, 300])
    s = encode(["a", "b", nothing])
    bytes = buildmeld([
            "T" => [("time", time, NOEXTRA), ("x", x, NOEXTRA), ("minus_x", x, ReconDict("t" => "inv")),
                ("x2", x, ReconDict("t" => " aff( 2 , 1 ) ")), ("n", n, NOEXTRA), ("s", s, NOEXTRA)],
            "U" => [("u", encode(Any[]), NOEXTRA)],
        ]; objects = ["obj" => encode(ReconDict("a" => 1, "b" => [1, 2]))],
        fmeta = ReconDict("title" => "t"))

    @testset "header and columns" begin
        r = openmeld(bytes)
        @test r.format === :meld
        @test r.codec === :none
        @test r.metadata == ReconDict("title" => "t")
        @test tablenames(r) == ["T", "U"]
        @test objectnames(r) == ["obj"]
        t = table(r, "T")
        @test t.variables == ["time", "x", "minus_x", "x2", "n", "s"]
        @test hasvariable(t, "x") && !hasvariable(t, "y")
        @test tableof(r, "u") === table(r, "U")
        @test tableof(r, "nope") === nothing
        @test_throws KeyError table(r, "nope")
        @test_throws KeyError object(r, "nope")
        @test_throws KeyError readcolumn(t, "nope")
        @test readcolumn(t, "time") == [0.0, 0.5, 1.0]
        @test readcolumn(t, "time") isa Vector{Float64}
        @test t["minus_x"] == [-1.0, -2.0, -3.0]
        @test readcolumn(t, "x2") == [3.0, 5.0, 7.0]
        @test transformof(t, "x2") == " aff( 2 , 1 ) "
        @test transformof(t, "x") === nothing
        @test readcolumn(t, "n") == [1, 2, 300] && readcolumn(t, "n") isa Vector{Int64}
        @test isequal(readcolumn(t, "s"), Any["a", "b", nothing])
        @test readcolumn(table(r, "U"), "u") == Any[]
        @test rowcount(t) == 3
        @test rowcount(table(r, "U")) == 0
        @test variablemetadata(t, "x") == ReconDict()
        @test fields(object(r, "obj")) == ReconDict("a" => 1, "b" => Any[1, 2])
        @test isavailable(object(r, "obj"))
        @test readcolumns(t, ["x", "n"]) == [[1.0, 2.0, 3.0], [1, 2, 300]]
        # The caller's own copy: changing it changes nothing cached
        c = readcolumn(t, "x")
        c[1] = 99.0
        @test readcolumn(t, "x") == [1.0, 2.0, 3.0]
        @test sprint(show, r) == "MeldReader(2 tables, 1 objects, codec :none)"
        @test sprint(show, t) == "MeldTable(\"T\", 6 variables)"
        close(r)
    end

    @testset "sources" begin
        path = tempname()
        write(path, bytes)
        @test openmeld(r -> readcolumn(r.tables[1], "x"), path) == [1.0, 2.0, 3.0]
        @test open(io -> openmeld(r -> readcolumn(r.tables[1], "x"), io), path) == [1.0, 2.0, 3.0]
        @test openmeld(r -> readcolumn(r.tables[1], "x"), BytesSource(bytes)) == [1.0, 2.0, 3.0]
        @test openmeld(r -> readcolumn(r.tables[1], "x"), view(bytes, 1:length(bytes))) == [1.0, 2.0, 3.0]
        # A small first read: the header takes a second
        src = CountingSource(bytes)
        r = openmeld(src; headerread = 20)
        @test src.reads[] == 2
        @test readcolumn(r.tables[1], "x") == [1.0, 2.0, 3.0]
        rm(path)
    end

    @testset "cache" begin
        src = CountingSource(bytes)
        r = openmeld(src)
        t = r.tables[1]
        @test src.reads[] == 1                        # the header
        readcolumn(t, "x")
        @test src.reads[] == 2
        readcolumn(t, "x")
        readcolumn(t, "minus_x")                      # an alias shares its signal's block
        readcolumn(t, "x2")
        @test src.reads[] == 2
        @test r.data.cache.hits == 3
        clearcache!(r)
        readcolumn(t, "x")
        @test src.reads[] == 3
        # Off
        src = CountingSource(bytes)
        r = openmeld(src; cachebytes = 0)
        readcolumn(r.tables[1], "x")
        readcolumn(r.tables[1], "x")
        @test src.reads[] == 3
        @test_throws ArgumentError openmeld(bytes; cachebytes = -1)
        # Least recently used out: room for two 3-double columns (24 bytes each)
        src = CountingSource(bytes)
        r = openmeld(src; cachebytes = 50)
        t = r.tables[1]
        readcolumn(t, "time")      # read 1
        readcolumn(t, "x")         # read 2
        readcolumn(t, "time")      # cached, now the most recent
        readcolumn(t, "n")         # read 3: x goes
        @test src.reads[] == 4
        readcolumn(t, "time")
        @test src.reads[] == 4
        readcolumn(t, "x")
        @test src.reads[] == 5
        @test r.data.cache.size <= 50
    end

    @testset "coalescing" begin
        src = CountingSource(bytes)
        r = openmeld(src)
        t = r.tables[1]
        cols = readcolumns(t)
        @test src.reads[] == 2                        # header + one read for every block
        @test cols[3] == [-1.0, -2.0, -3.0]
        @test readcolumns(t) == cols                  # cached now
        @test src.reads[] == 2
        # A gap of more than 16 KiB splits the reads
        big = encode(zeros(3000))                     # 27 KiB
        b2 = buildmeld(["T" => [("a", x, NOEXTRA), ("big", big, NOEXTRA), ("c", n, NOEXTRA)]])
        src = CountingSource(b2)
        t = openmeld(src).tables[1]
        @test readcolumns(t, ["c", "a"]) == [[1, 2, 300], [1.0, 2.0, 3.0]]
        @test src.reads[] == 3
        # A gap within 16 KiB does not
        b3 = buildmeld(["T" => [("a", x, NOEXTRA), ("mid", encode(zeros(1000)), NOEXTRA), ("c", n, NOEXTRA)]])
        src = CountingSource(b3)
        t = openmeld(src).tables[1]
        @test readcolumns(t, ["c", "a", "a"]) == [[1, 2, 300], [1.0, 2.0, 3.0], [1.0, 2.0, 3.0]]
        @test src.reads[] == 2
    end

    @testset "missing data (6.4)" begin
        b = buildmeld(["T" => [("a", x, NOEXTRA), ("p", x, ReconDict("i" => "????")),
            ("q", x, ReconDict("l" => -1)), ("r", x, ReconDict("i" => true))]];
            objects = ["o" => encode(ReconDict())])
        r = openmeld(b)
        t = r.tables[1]
        @test isavailable(t, "a")
        @test !isavailable(t, "p") && !isavailable(t, "q") && !isavailable(t, "r")
        @test_throws MissingDataError readcolumn(t, "p")
        @test_throws MissingDataError readcolumns(t)
        @test caught(() -> readcolumn(t, "q")) isa MissingDataError
        @test sprint(showerror, caught(() -> readcolumn(t, "p"))) == "MissingDataError: the data of T.p was never written (6.4)"
        # Missing variables are left out of the canonical form and of Tables.columns
        @test collect(keys(canonical(r)["tables"]["T"]["variables"])) == ["a"]
        @test Tables.columnnames(Tables.columns(t)) == [:a]
        # Objects too
        h = ReconDict("tabs" => ReconDict(), "objs" => ReconDict("o" => ReconDict("i" => "????", "l" => "????")))
        hb = encode(h)
        b = vcat(codeunits("recon:meld:v01"), reinterpret(UInt8, [hton(UInt32(length(hb)))]), hb)
        r = openmeld(b)
        @test !isavailable(r.objects[1])
        @test_throws MissingDataError fields(r.objects[1])
        @test isempty(canonical(r)["objects"])
    end

    @testset "damaged files" begin
        @test errkind(() -> openmeld(UInt8[])) == :identifier
        @test errkind(() -> openmeld(Vector{UInt8}("recon:wall:v01\0\0\0\0"))) == :identifier
        @test errkind(() -> openmeld(Vector{UInt8}("recon:meld:v01\0\0"))) == :truncated
        @test errkind(() -> openmeld(vcat(Vector{UInt8}("recon:meld:v01"), UInt8[0, 0, 0, 9], encode(1)))) == :truncated
        @test errkind(() -> openmeld(vcat(Vector{UInt8}("recon:meld:v01"), UInt8[0, 0, 0, 1], encode(1)))) == :header
        # A block overlapping the header (1.3.3), one past the end, one with bytes after the column
        h = ReconDict("tabs" => ReconDict("T" => ReconDict("vars" => ["a", "b", "c"],
            "toff" => ReconDict("a" => ReconDict("i" => 0, "l" => 4), "b" => ReconDict("i" => 1000, "l" => 4),
                "c" => ReconDict("i" => 0, "l" => 0)))), "objs" => ReconDict())
        hb = encode(h)
        b = vcat(Vector{UInt8}("recon:meld:v01"), reinterpret(UInt8, [hton(UInt32(length(hb)))]), hb)
        t = openmeld(b).tables[1]
        @test errkind(() -> readcolumn(t, "a")) == :block
        @test errkind(() -> readcolumn(t, "b")) == :truncated
        t = openmeld(buildmeld(["T" => [("a", vcat(x, 0x01), NOEXTRA), ("e", UInt8[], NOEXTRA),
            ("m", encode(1), NOEXTRA)]])).tables[1]
        @test errkind(() -> readcolumn(t, "a")) == :column
        @test errkind(() -> readcolumn(t, "e")) == :column
        @test errkind(() -> readcolumn(t, "m")) == :type
        # An object that is not a map (5.4)
        r = openmeld(buildmeld([]; objects = ["o" => encode([1])]))
        @test errkind(() -> fields(r.objects[1])) == :object
        # Columns of different lengths (5.3.4)
        t = openmeld(buildmeld(["T" => [("a", x, NOEXTRA), ("b", encode([1.0]), NOEXTRA)]])).tables[1]
        @test errkind(() -> Tables.columns(t)) == :column
        @test errkind(() -> canonical(openmeld(buildmeld(["T" => [("a", x, NOEXTRA), ("b", encode([1.0]), NOEXTRA)]])))) == :column
    end

    @testset "tolerance (3, 4)" begin
        # nil and absent maps, unknown keys, repeated and non-string names, names of every kind
        h = ReconDict("fmeta" => nothing, "extra" => 1, "objs" => nothing,
            "tabs" => ReconDict("T" => ReconDict("vars" => Any["a", "a", 3, "b"], "tmeta" => nothing,
                "vmeta" => ReconDict("a" => ReconDict("u" => "m")), "toff" => ReconDict("b" => ReconDict("i" => 0, "l" => 1, "t" => "")),
                "junk" => [1]), 5 => ReconDict(), "N" => 7))
        hb = encode(h)
        r = openmeld(vcat(Vector{UInt8}("recon:meld:v01"), reinterpret(UInt8, [hton(UInt32(length(hb)))]), hb))
        @test r.metadata == ReconDict()
        @test tablenames(r) == ["T", "N"]
        t = r.tables[1]
        @test t.variables == ["a", "b"]
        @test !isavailable(t, "a")                     # no toff entry
        @test transformof(t, "b") === nothing
        @test variablemetadata(t, "a") == ReconDict("u" => "m")
        @test variablemetadata(t, "b") == ReconDict()
        @test r.tables[2].variables == String[]
        @test isempty(r.objects)
    end

    @testset "invalid transforms (8.3)" begin
        t = openmeld(buildmeld(["T" => [("a", x, NOEXTRA), ("bad", x, ReconDict("t" => "sqrt")),
            ("num", x, ReconDict("t" => 2))]])).tables[1]
        @test (@test_logs (:warn, r"T.bad: InvalidTransformError") readcolumn(t, "bad")) == [1.0, 2.0, 3.0]
        @test (@test_logs readcolumn(t, "bad")) == [1.0, 2.0, 3.0]      # reported once
        @test (@test_logs (:warn, r"T.num") readcolumn(t, "num")) == [1.0, 2.0, 3.0]
        @test transformof(t, "num") === nothing
    end
end
