# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

using ReconFormat.MsgPack: encode

@testset "wall reader" begin
    header = ReconDict("fmeta" => ReconDict("title" => "w"),
        "tabs" => ReconDict(
            "T" => ReconDict("sigs" => ["time", "x", "flag"],
                "als" => ReconDict("minus_x" => ReconDict("s" => "x", "t" => "inv"),
                    "x2" => ReconDict("s" => "x", "t" => "aff(2,1)"), "nflag" => ReconDict("s" => "flag", "t" => "inv"),
                    "bad" => ReconDict("s" => "minus_x"), "none" => ReconDict("s" => "nope"), "time" => ReconDict("s" => "x")),
                "tmeta" => ReconDict("solver" => "dassl"), "vmeta" => ReconDict("x" => ReconDict("units" => "m"))),
            "U" => ReconDict("sigs" => ["u"])),
        "objs" => ReconDict("O" => ReconDict("kind" => "params"), "T" => ReconDict()))
    rows = [ReconDict("T" => Any[0.0, 1.0, true]), ReconDict("O" => ReconDict("a" => 1, "b" => 2)),
        ReconDict("T" => Any[0.5, 2.0, false]), ReconDict("U" => [7]), ReconDict("other" => [1, 2]),
        ReconDict("O" => ReconDict("b" => nothing, "c" => [1])), ReconDict("T" => Any[1.0, 3.0, true])]
    bytes = buildwall(header, rows)

    @testset "tables, aliases, objects" begin
        w = openwall(bytes)
        @test w.format === :wall
        @test w.metadata == ReconDict("title" => "w")
        @test !istruncated(w) && !iscorrupt(w)
        @test tablenames(w) == ["T", "U"]
        @test objectnames(w) == ["O"]                  # T is a table's name (4.1)
        t = table(w, "T")
        @test t.signals == ["time", "x", "flag"]
        @test t.aliases == ["minus_x", "x2", "nflag", "bad", "none"]   # time is a signal already
        @test t.variables == vcat(t.signals, t.aliases)
        @test rowcount(t) == 3
        @test readcolumn(t, "time") == [0.0, 0.5, 1.0]
        @test readcolumn(t, "x") isa Vector{Float64}
        @test t["minus_x"] == [-1.0, -2.0, -3.0]
        @test readcolumn(t, "x2") == [3.0, 5.0, 7.0]
        @test readcolumn(t, "flag") == [true, false, true] && readcolumn(t, "flag") isa Vector{Bool}
        @test readcolumn(t, "nflag") == [false, true, false]
        @test aliasof(t, "minus_x") == "x" && aliasof(t, "x") === nothing
        @test transformof(t, "x2") == "aff(2,1)" && transformof(t, "x") === nothing
        # Aliases of aliases and of unknown names are unavailable (5.2.1)
        @test !isavailable(t, "bad") && !isavailable(t, "none") && isavailable(t, "x2")
        @test_throws MissingDataError readcolumn(t, "bad")
        @test variablemetadata(t, "x") == ReconDict("units" => "m")
        @test t.metadata == ReconDict("solver" => "dassl")
        @test readcolumn(table(w, "U"), "u") == [7]
        @test readcolumns(t, ["x", "time"]) == [[1.0, 2.0, 3.0], [0.0, 0.5, 1.0]]
        o = object(w, "O")
        @test o.metadata == ReconDict("kind" => "params")
        @test isequal(fields(o), ReconDict("a" => 1, "b" => nothing, "c" => Any[1]))
        f = fields(o)
        f["c"][1] = 99                                 # the caller's own
        @test fields(o)["c"] == [1]
        @test isavailable(o)
        @test tableof(w, "nflag") === t
        c = readcolumn(t, "x")
        c[1] = -5.0
        @test readcolumn(t, "x")[1] == 1.0
        @test sprint(show, w) == "Wall(2 tables, 1 objects)"
        close(w)
    end

    @testset "column types" begin
        h = ReconDict("tabs" => ReconDict("T" => ReconDict("sigs" => ["f", "i", "u", "m", "s", "e", "n"])), "objs" => ReconDict())
        w = openwall(buildwall(h, [
            ReconDict("T" => Any[Float32(0.5), 1, 1, 1, "a", nothing, 1]),
            ReconDict("T" => Any[1.5, -300, typemax(UInt64), 2.5, "b", nothing, Int64(2)^40]),
            ReconDict("T" => Any[Float32(2.5), typemin(Int64), 3, Float32(1.5), [1], nothing, 3]),
        ]))
        t = w.tables[1]
        @test readcolumn(t, "f") == [0.5, 1.5, 2.5] && eltype(readcolumn(t, "f")) == Float64
        @test readcolumn(t, "i") == [1, -300, typemin(Int64)] && eltype(readcolumn(t, "i")) == Int64
        @test readcolumn(t, "u") == UInt64[1, typemax(UInt64), 3] && eltype(readcolumn(t, "u")) == UInt64
        @test readcolumn(t, "m") == [1.0, 2.5, 1.5] && eltype(readcolumn(t, "m")) == Float64
        @test isequal(readcolumn(t, "s"), Any["a", "b", Any[1]])
        @test isequal(readcolumn(t, "e"), Any[nothing, nothing, nothing])
        @test readcolumn(t, "n") == [1, 2^40, 3]
        # Each the same as a meld column holding the same values
        for (k, v) in enumerate(t.signals)
            col = [r["T"][k] for r in [ReconDict("T" => Any[Float32(0.5), 1, 1, 1, "a", nothing, 1]),
                ReconDict("T" => Any[1.5, -300, typemax(UInt64), 2.5, "b", nothing, Int64(2)^40]),
                ReconDict("T" => Any[Float32(2.5), typemin(Int64), 3, Float32(1.5), [1], nothing, 3])]]
            m = ReconFormat.MsgPack.unpack_column(encode(col))[1]
            @test isequal(m, readcolumn(t, v)) && typeof(m) == typeof(readcolumn(t, v))
        end
        # No rows: empty columns
        w = openwall(buildwall(h))
        @test readcolumn(w.tables[1], "f") == Any[]
        @test rowcount(w.tables[1]) == 0
    end

    @testset "every truncation (9.1, 9.3)" begin
        start = length(buildwall(header))
        ends = cumsum([length(wallentry(r)) for r in rows]) .+ start
        for cut in start:length(bytes)
            w = openwall(bytes[1:cut])
            complete = count(<=(cut), ends)
            @test istruncated(w) == !(cut == start || cut in ends)
            @test rowcount(table(w, "T")) == count(r -> haskey(r, "T"), rows[1:complete])
            # Every column has as many values as there are rows
            @test all(length(readcolumn(table(w, "T"), s)) == rowcount(table(w, "T")) for s in ("time", "x", "flag"))
        end
        # A header cut short is an error
        @test errkind(() -> openwall(bytes[1:start-1])) == :truncated
        @test errkind(() -> openwall(bytes[1:10])) == :identifier
    end

    @testset "corrupt entries (9.2)" begin
        good = wallentry(ReconDict("T" => Any[0.0, 1.0, true]))
        for bad in [UInt8[0xc1], UInt8[], encode(ReconDict("T" => [1.0])), encode(ReconDict("T" => 1)),
            encode([1, 2]), encode(ReconDict("O" => [1])), vcat(encode(ReconDict("T" => Any[0.0, 1.0, true])), 0x00),
            UInt8[0x81, 0xa1, UInt8('T'), 0x93, 0xcb, 0x00]]
            b = vcat(buildwall(header), good, wallentry(bad), good)
            w = @test_logs (:warn, r"cannot be read") match_mode = :any openwall(b)
            @test iscorrupt(w)
            @test rowcount(table(w, "T")) == 1                 # the row before it; nothing from it
            @test refresh!(w) == 0                             # read no further
        end
        # Several keys in one entry are read in turn; undeclared names skipped (5.1.4)
        b = buildwall(header, [ReconDict("T" => Any[0.0, 1.0, true], "zz" => 1, "U" => [5], "O" => ReconDict("q" => 1))])
        w = openwall(b)
        @test !iscorrupt(w)
        @test rowcount(table(w, "T")) == 1 && readcolumn(table(w, "U"), "u") == [5]
        @test fields(object(w, "O")) == ReconDict("q" => 1)
        # Keys of every string format, and a key that is no table
        b = buildwall(header, [vcat(0x81, 0xd9, 0x01, UInt8('U'), 0x91, 0x01), vcat(0x81, 0xda, 0x00, 0x01, UInt8('U'), 0x91, 0x02),
            vcat(0x81, 0xdb, 0x00, 0x00, 0x00, 0x01, UInt8('U'), 0x91, 0x03), vcat(0x81, 0x01, 0x91, 0x04)])
        w = openwall(b)
        @test readcolumn(table(w, "U"), "u") == [1, 2, 3]
        @test !iscorrupt(w)
    end

    @testset "growing wall: refresh!" begin
        path = tempname()
        write(path, vcat(buildwall(header), wallentry(rows[1])))
        w = openwall(path)
        t = table(w, "T")
        @test rowcount(t) == 1
        @test refresh!(w) == 0
        e3 = wallentry(rows[3])
        open(io -> write(io, e3[1:5]), path, "a")       # half an entry
        @test refresh!(w) == 0
        @test istruncated(w)
        open(io -> write(io, e3[6:end]), path, "a")
        @test refresh!(w) == 1
        @test !istruncated(w)
        @test readcolumn(t, "x") == [1.0, 2.0]
        open(io -> write(io, wallentry(rows[2]), wallentry(rows[4]), wallentry(rows[7])), path, "a")
        @test refresh!(w) == 2
        @test readcolumn(t, "minus_x") == [-1.0, -2.0, -3.0]
        @test fields(object(w, "O")) == ReconDict("a" => 1, "b" => 2)
        open(io -> write(io, wallentry(UInt8[0xc1]), wallentry(rows[1])), path, "a")
        @test (@test_logs (:warn, r"cannot be read") refresh!(w)) == 0
        @test iscorrupt(w)
        @test refresh!(w) == 0
        close(w)
        rm(path)
        # do-block form, and from an IO
        @test openwall(w -> rowcount(w.tables[1]), bytes) == 3
        @test open(io -> openwall(w -> rowcount(w.tables[1]), io), (p = tempname(); write(p, bytes); p)) == 3
    end

    @testset "tolerance" begin
        h = ReconDict("fmeta" => nothing, "x" => 1, "tabs" => ReconDict("T" => ReconDict("sigs" => Any["a", 1, "a", "b"],
                "als" => nothing, "tmeta" => nothing, "vmeta" => nothing, "q" => 2), 3 => ReconDict()),
            "objs" => ReconDict("O" => nothing))
        w = openwall(buildwall(h, [ReconDict("T" => [1, 2, 3, 4])]))
        t = w.tables[1]
        @test t.signals == ["a", "b"]                    # the first "a"; 1 keeps its position
        @test readcolumn(t, "a") == [1] && readcolumn(t, "b") == [4]
        @test w.metadata == ReconDict() && t.metadata == ReconDict()
        @test object(w, "O").metadata == ReconDict()
        w = openwall(buildwall(ReconDict()))
        @test isempty(w.tables) && isempty(w.objects)
    end

    @testset "performance: 100 000 rows × 20 doubles" begin
        h = ReconDict("tabs" => ReconDict("T" => ReconDict("sigs" => ["s$k" for k in 1:20])), "objs" => ReconDict())
        entry = wallentry(ReconDict("T" => collect(1.0:20.0)))
        b = vcat(buildwall(h), repeat(entry, 100_000))
        openwall(b[1:length(buildwall(h))+10*length(entry)])  # compiled
        stats = @timed openwall(b)
        w = stats.value
        @test rowcount(w.tables[1]) == 100_000
        @test readcolumn(w.tables[1], "s20") == fill(20.0, 100_000)
        @info "wall of 100 000 rows × 20 doubles ($(round(length(b) / 2^20; digits = 1)) MiB) read in $(round(stats.time; digits = 3)) s, $(round(stats.bytes / 2^20; digits = 1)) MiB allocated"
        @test stats.time < 5
    end
end
