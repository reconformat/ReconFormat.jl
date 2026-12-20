# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Every conformance fixture written again by the writers and read back: it must still match
# its expected.json. Walls are rewritten as walls and converted with wall2meld; melds are
# written uncompressed and gzipped, with and without the shuffle. Plus, when
# RECON_TEST_PYTHON names a Python with msgpack, recon-spec's reference reader reads files the
# writers wrote.

const REWRITE_FIXTURES = joinpath(@__DIR__, "fixtures")
const COMPRESSIONS = [(compress = :none,), (compress = :gzip,), (compress = :gzip, shuffle = false)]

nometa(m) = isempty(m) ? nothing : m

function rewrite_wall(wall::Wall)
    io = IOBuffer()
    WallWriter(io; metadata = nometa(wall.metadata)) do w
        tables = map(wall.tables) do table
            t = addtable!(w, table.name; metadata = nometa(table.metadata))
            for s in table.signals
                addsignal!(t, s; metadata = nometa(variablemetadata(table, s)))
            end
            for a in table.aliases
                addalias!(t, a, aliasof(table, a); transform = transformof(table, a),
                    metadata = nometa(variablemetadata(table, a)))
            end
            t
        end
        objects = [addobject!(w, o.name; metadata = nometa(o.metadata)) for o in wall.objects]
        finalize!(w)
        for (table, t) in zip(wall.tables, tables)
            columns = [ReconFormat.storedcolumn(table, s) for s in table.signals]
            for r in 1:rowcount(table)
                addrow!(t, Any[c[r] for c in columns])
            end
        end
        for (o, ow) in zip(wall.objects, objects)
            addfields!(ow, fields(o))
        end
    end
    return take!(io)
end

# A meld does not record which variables are aliases: each is written as a signal, transformed
function rewrite_meld(meld::MeldReader; kwargs...)
    io = IOBuffer()
    MeldWriter(io; metadata = nometa(meld.metadata), kwargs...) do w
        tables = map(meld.tables) do table
            t = addtable!(w, table.name; metadata = nometa(table.metadata))
            for v in table.variables
                addsignal!(t, v; metadata = nometa(variablemetadata(table, v)))
            end
            t
        end
        objects = [addobject!(w, o.name; metadata = nometa(o.metadata)) for o in meld.objects]
        finalize!(w)
        for (table, t) in zip(meld.tables, tables)
            for (v, c) in zip(table.variables, readcolumns(table))
                writecolumn!(t, v, c)
            end
        end
        for (o, ow) in zip(meld.objects, objects)
            addfields!(ow, fields(o))
        end
    end
    return take!(io)
end

dumped(x) = JSON.parse(dumpcanonical(x))

@testset "fixtures written again" begin
    index = JSON.parse(read(joinpath(REWRITE_FIXTURES, "index.json"), String))["fixtures"]
    usable = [f for f in index if !get(f, "error", false) && haskey(f, "expected")]
    @test length(usable) >= 15
    for f in usable
        @testset "$(f["name"])" begin
            path = joinpath(REWRITE_FIXTURES, f["file"])
            expected = JSON.parse(read(joinpath(REWRITE_FIXTURES, f["expected"]), String))
            if endswith(f["file"], ".wll")
                quiet() do
                    openwall(path) do wall
                        again = rewrite_wall(wall)
                        openwall(again) do r
                            @test !istruncated(r) && !iscorrupt(r)
                        end
                        @test jsonmatch(expected, dumped(again))
                        asmeld = merge(expected, Dict("format" => "meld"))
                        for c in COMPRESSIONS
                            io = IOBuffer()
                            wall2meld(wall, io; c...)
                            @test jsonmatch(asmeld, dumped(take!(io)))
                        end
                    end
                end
            else
                quiet() do
                    openmeld(path) do meld
                        for c in COMPRESSIONS
                            @test jsonmatch(expected, dumped(rewrite_meld(meld; c...)))
                        end
                    end
                end
            end
        end
    end

    @testset "wall2meld" begin
        # Stored types are kept: integers among floats, float 32
        als = ReconDict("na" => ReconDict("s" => "a", "t" => "inv"),
            "bad" => ReconDict("s" => "a", "t" => "neg"),
            "odd" => ReconDict("s" => "a", "t" => 1),
            "of" => ReconDict("s" => "na"))
        tab = ReconDict("sigs" => ["a", "b"], "als" => als,
            "vmeta" => ReconDict("na" => ReconDict("u" => 1)))
        header = ReconDict("tabs" => ReconDict("T" => tab), "objs" => ReconDict("O" => ReconDict()))
        wall = buildwall(header, [ReconDict("T" => Any[1, 1.5f0]), ReconDict("T" => Any[2.5, 2.5f0]),
            ReconDict("O" => ReconDict("k" => 1)), ReconDict("O" => ReconDict("j" => 2))])
        mktempdir() do dir
            src = joinpath(dir, "w.wll")
            write(src, wall)
            dest = joinpath(dir, "w.mld")
            @test_logs (:warn, r"bad is left out") (:warn, r"odd is left out") (:warn, r"of is left out") match_mode = :any wall2meld(src, dest)
            openmeld(dest) do r
                t = table(r, "T")
                @test t.variables == ["a", "b", "na"]
                b = read(dest)
                e = rawheader(b)[1]["tabs"]["T"]["toff"]["a"]
                @test map(typeof, MsgPack.decode(b[e["i"]+1:e["i"]+e["l"]])) == [Int64, Float64]
                @test readcolumn(t, "b") isa Vector{Float32}
                @test readcolumn(t, "na") == Any[-1, -2.5]
                @test variablemetadata(t, "na") == ReconDict("u" => 1)
                @test fields(object(r, "O")) == ReconDict("k" => 1, "j" => 2)
            end
        end
    end

    py = get(ENV, "RECON_TEST_PYTHON", "")
    spec = get(ENV, "RECON_SPEC", joinpath(@__DIR__, "..", "..", "recon-spec"))
    if !isempty(py)
        @testset "read by recon-spec's reference reader" begin
            mktempdir() do dir
                x = collect(range(0.0, 1.0; length = 100))
                files = Dict{String,Vector{UInt8}}()
                for c in COMPRESSIONS
                    files["meld-$(c.compress)-$(get(c, :shuffle, true)).mld"] = meldbytes(; c...) do w
                        t = addtable!(w, "T"; metadata = Dict("k" => "v"))
                        addsignal!(t, "x")
                        addsignal!(t, "f")
                        addsignal!(t, "i")
                        addsignal!(t, "s")
                        addalias!(t, "ax", "x"; transform = "aff(2,1)")
                        o = addobject!(w, "O")
                        finalize!(w)
                        writecolumn!(t, "x", x)
                        writecolumn!(t, "f", Float32.(x))
                        writecolumn!(t, "i", collect(1:100))
                        writecolumn!(t, "s", [string(k) for k in 1:100])
                        addfields!(o; a = 1)
                    end
                end
                files["wall.wll"] = wallbytes() do w
                    t = addtable!(w, "T")
                    addsignal!(t, "x")
                    addalias!(t, "nx", "x"; transform = "inv")
                    finalize!(w)
                    addrows!(t, reshape(x, :, 1))
                end
                for (name, bytes) in files
                    path = joinpath(dir, name)
                    write(path, bytes)
                    out = read(`$py -I $(joinpath(spec, "tools", "reference_reader.py")) $path`, String)
                    @test jsonmatch(JSON.parse(out), dumped(bytes))
                end
            end
        end
    end
end
