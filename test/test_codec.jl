# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Compressed melds (CLARIFICATIONS 7, D12): gzip, bzip2, the shuffle filter, refused codecs

using CodecBzip2: Bzip2Compressor
using CodecZlib: GzipCompressor, ZlibCompressor
using ReconFormat: unshuffle, inflate
using ReconFormat.MsgPack: encode

gz(b) = transcode(GzipCompressor, b)
bz(b) = transcode(Bzip2Compressor, b)

@testset "codecs" begin
    E = ReconDict()
    x = encode([1.0, 2.0, 3.0])
    n = encode([1, 2, 300])
    obj = encode(ReconDict("k" => "v"))

    @testset "comp → codec" begin
        for (comp, codec) in [(:absent, :none), (nothing, :none), (false, :none), (true, :bzip2),
            ("gzip", :gzip), ("lzma", "lzma"), (1, 1), ("none", "none"), ("GZIP", "GZIP")]
            r = openmeld(buildmeld(["T" => [("x", x, E)]]; comp))
            @test isequal(r.codec, codec)
        end
    end

    @testset "gzip" begin
        gx = gz(x)
        b = buildmeld(["T" => [("x", gx, E), ("minus_x", gx, ReconDict("t" => "inv")), ("n", gz(n), E)]];
            objects = ["o" => gz(obj)], comp = "gzip")
        r = openmeld(b)
        @test r.codec === :gzip
        t = r.tables[1]
        @test readcolumn(t, "x") == [1.0, 2.0, 3.0]
        @test readcolumn(t, "minus_x") == [-1.0, -2.0, -3.0]
        @test readcolumns(t) == [[1.0, 2.0, 3.0], [-1.0, -2.0, -3.0], [1, 2, 300]]
        @test fields(r.objects[1]) == ReconDict("k" => "v")
        # Coalesced reads decompress each block
        src = CountingSource(b)
        t = openmeld(src).tables[1]
        @test readcolumns(t, ["n", "x"]) == [[1, 2, 300], [1.0, 2.0, 3.0]]
        @test src.reads[] == 2
        # A large column
        v = collect(1.0:100_000.0)
        t = openmeld(buildmeld(["T" => [("v", gz(encode(v)), E)]]; comp = "gzip")).tables[1]
        @test readcolumn(t, "v") == v
    end

    @testset "bzip2" begin
        r = openmeld(buildmeld(["T" => [("x", bz(x), E), ("n", bz(n), E)]]; objects = ["o" => bz(obj)], comp = true))
        @test r.codec === :bzip2
        @test readcolumns(r.tables[1]) == [[1.0, 2.0, 3.0], [1, 2, 300]]
        @test fields(r.objects[1]) == ReconDict("k" => "v")
        # bzip2 may expand a block far beyond deflate's 1032:1
        z = zeros(1_000_000)
        t = openmeld(buildmeld(["T" => [("z", bz(encode(z)), E)]]; comp = true)).tables[1]
        @test readcolumn(t, "z") == z
    end

    @testset "damaged blocks" begin
        gx = gz(x)
        cases = [
            "not gzip" => x,
            "zlib, not gzip" => transcode(ZlibCompressor, x),
            "truncated" => gx[1:end-5],
            "bad CRC" => (c = copy(gx); c[end-5] ⊻= 0xff; c),
            "trailing bytes" => vcat(gx, 0x00),
            "two members" => vcat(gx, gx),
            "short" => gx[1:10],
        ]
        for (what, block) in cases
            t = openmeld(buildmeld(["T" => [("x", block, E)]]; comp = "gzip")).tables[1]
            @test errkind(() -> readcolumn(t, "x")) == :codec
        end
        for block in [x, bz(x)[1:end-3], vcat(bz(x), 0x00)]
            t = openmeld(buildmeld(["T" => [("x", block, E)]]; comp = true)).tables[1]
            @test errkind(() -> readcolumn(t, "x")) == :codec
        end
        # A gzip member decompressing to a non-column
        t = openmeld(buildmeld(["T" => [("x", gz(encode(1)), E)]]; comp = "gzip")).tables[1]
        @test errkind(() -> readcolumn(t, "x")) == :type
        # Output is bounded: never sized from ISIZE, never past the limit
        big = gz(zeros(UInt8, 10_000))
        @test errkind(() -> inflate(ReconFormat.GzipDecompressor(), big, 1000, "gzip")) == :codec
        @test length(inflate(ReconFormat.GzipDecompressor(), big, 10_000, "gzip")) == 10_000
        lie = copy(big)
        lie[end-3:end] .= 0xff            # ISIZE says 4 GiB
        @test errkind(() -> inflate(ReconFormat.GzipDecompressor(), lie, 1_000_000, "gzip")) == :codec
        @test ReconFormat.gzip_limit(100) == 1032 * 100 + 4096
    end

    @testset "unknown codecs refused (7.5)" begin
        for comp in ["lzma", 1, 2.5, "none", ReconDict("a" => 1), Any["gzip"]]
            r = openmeld(buildmeld(["T" => [("x", x, ReconDict("t" => "inv"))]]; objects = ["o" => obj], comp))
            # The header reads
            @test tablenames(r) == ["T"]
            @test r.tables[1].variables == ["x"]
            @test transformof(r.tables[1], "x") == "inv"
            # The data does not: never read as uncompressed
            e = caught(() -> readcolumn(r.tables[1], "x"))
            @test e isa UnsupportedCodecError && isequal(e.codec, comp)
            @test_throws UnsupportedCodecError readcolumns(r.tables[1])
            @test_throws UnsupportedCodecError fields(r.objects[1])
            @test_throws UnsupportedCodecError canonical(r)
            @test_throws UnsupportedCodecError Tables.columns(r.tables[1])
        end
        @test sprint(showerror, UnsupportedCodecError("lzma")) ==
              "UnsupportedCodecError: the data is compressed with the codec \"lzma\", which this reader cannot decompress (CLARIFICATIONS 7.5)"
    end

    @testset "unshuffle" begin
        for T in (Float64, Float32), len in (0, 1, 2, 15, 16, 20, 65535, 65536, 100_000)
            v = T.(randn(len))
            b = shuffled(v)
            u = unshuffle(b)
            if len == 0
                @test u == Any[]
            else
                @test u isa Vector{T}
                @test u == v
            end
            # The same column, not shuffled, decodes to the same
            len > 0 && @test ReconFormat.MsgPack.unpack_column(encode(v))[1] == u
        end
        @test unshuffle(view(shuffled([1.5, -2.5]), 1:19)) == [1.5, -2.5]
        # Special values survive
        special = [NaN, Inf, -Inf, -0.0, 0.0, floatmax(), nextfloat(0.0)]
        @test isequal(unshuffle(shuffled(special)), special)
        # Not shuffled float columns
        bad = [
            UInt8[],                                    # empty
            encode(1),                                  # not an array
            UInt8[0xdc, 0x00],                          # a short array header
            vcat(0x91, 0xcb),                           # too short for one record
            UInt8[0x90, 0x00],                          # bytes after an empty column
            encode([1, 2]),                             # integers
            vcat(shuffled([1.0, 2.0]), 0x00),           # a byte too many
            shuffled([1.0, 2.0])[1:end-1],              # a byte too few
            (b = shuffled([1.0, 2.0]); b[3] = 0xca; b), # mixed markers
            vcat(0x92, [0xcb, 0xca], zeros(UInt8, 12)), # mixed widths
        ]
        for b in bad
            @test errkind(() -> unshuffle(b)) == :column
        end
    end

    @testset "shuffle filter (7.7)" begin
        y = [1.0, 1.125, 1.25]
        f32 = Float32[0.1, 0.2]
        sy = gz(shuffled(y))
        S = ReconDict("f" => "shuffle")
        b = buildmeld(["T" => [("y", sy, S), ("minus_y", sy, ReconDict("f" => "shuffle", "t" => "inv")),
            ("f32", gz(shuffled(f32)), S), ("n", gz(n), E), ("nil", gz(n), ReconDict("f" => nothing))]];
            objects = ["o" => gz(obj)], comp = "gzip")
        src = CountingSource(b)
        r = openmeld(src)
        t = r.tables[1]
        @test readcolumn(t, "y") == y
        @test readcolumn(t, "minus_y") == -y
        @test readcolumn(t, "f32") == f32 && readcolumn(t, "f32") isa Vector{Float32}
        @test readcolumn(t, "n") == [1, 2, 300]
        @test readcolumn(t, "nil") == [1, 2, 300]
        @test r.data.cache.hits == 2                     # minus_y shared y's column; f32 read twice
        @test fields(r.objects[1]) == ReconDict("k" => "v")
        # The filter is part of the cache key: the same block unfiltered is another column
        @test ReconFormat.Block(1, 2, true) != ReconFormat.Block(1, 2, false)
        # A filter with a comp that is not a string, or a filter this reader does not know
        for comp in [:absent, false, true]
            block = comp === true ? bz(shuffled(y)) : shuffled(y)
            t = openmeld(buildmeld(["T" => [("y", block, S), ("n", comp === true ? bz(n) : n, E)]]; comp)).tables[1]
            e = caught(() -> readcolumn(t, "y"))
            @test e isa UnsupportedFilterError && e.filter == "shuffle" && e.variable == "T.y"
            @test readcolumn(t, "n") == [1, 2, 300]     # the rest of the file reads
            @test isavailable(t, "y")
        end
        for f in ["lz4", "SHUFFLE", 1, true]
            t = openmeld(buildmeld(["T" => [("y", sy, ReconDict("f" => f)), ("n", gz(n), E)]]; comp = "gzip")).tables[1]
            @test_throws UnsupportedFilterError readcolumn(t, "y")
            @test_throws UnsupportedFilterError readcolumns(t)
            @test readcolumn(t, "n") == [1, 2, 300]
        end
        @test sprint(showerror, UnsupportedFilterError("lz4", "T.y")) ==
              "UnsupportedFilterError: T.y has the filter \"lz4\", which this reader cannot read (CLARIFICATIONS 7.7)"
        # A shuffled block that is not a float column
        t = openmeld(buildmeld(["T" => [("n", gz(n), S)]]; comp = "gzip")).tables[1]
        @test errkind(() -> readcolumn(t, "n")) == :column
    end
end
