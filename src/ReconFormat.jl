# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

"""
    ReconFormat

Read and write the recon simulation-results formats, wall and meld, in pure Julia.

The format is specified in recon-spec's `SPEC.md` and the normative `CLARIFICATIONS.md`
(<https://github.com/reconformat/recon-spec>).
"""
module ReconFormat

import DataAPI
import Downloads
import Mmap
import Tables
import TranscodingStreams
using CodecBzip2: Bzip2Decompressor
using CodecZlib: GzipCompressor, GzipDecompressor

export ReconError, ReconFormatError, InvalidTransformError, HttpError, SourceChangedError
export MissingDataError, UnsupportedCodecError, UnsupportedFilterError
export ReconDict
export ByteSource, BytesSource, IOSource, URLSource, bytesource, readexactly, sourcesize
export Transform, InvTransform, AffTransform, parse_transform, apply_transform, transform_string
export ReconFile, ReconTable, ReconObject, MeldReader, MeldTable, MeldObject
export Wall, WallTable, WallObject, ReconColumns
export openmeld, openwall, openrecon, refresh!, istruncated, iscorrupt, clearcache!
export tablenames, objectnames, table, object, tableof, hasvariable, variablemetadata
export transformof, aliasof, isavailable, readcolumn, readcolumns, rowcount, fields
export canonical, dumpcanonical
export ReconWriter, TableWriter, ObjectWriter, WallWriter, MeldWriter
export WallTableWriter, MeldTableWriter, WallObjectWriter, MeldObjectWriter
export addtable!, addsignal!, addalias!, addobject!, finalize!, addrow!, addrows!, addfields!
export writecolumn!, wall2meld, writerecon
export ReconData, ReconDataTable, ReconDataObject, recondata, recontable, todiffeqarray
export interpolant, interpolants

"""
    ReconFormat.version() -> VersionNumber

The version of this package, as its `Project.toml` gives it.
"""
version()::VersionNumber = something(pkgversion(@__MODULE__))

include("errors.jl")
include("utf8.jl")
include("dict.jl")
include("msgpack.jl")
include("source.jl")
include("url.jl")
include("transform.jl")
include("codec.jl")
include("cache.jl")
include("common.jl")
include("meld.jl")
include("wall.jl")
include("tables.jl")
include("dump.jl")
include("writer.jl")
include("data.jl")
include("dyad.jl")
include("sink.jl")
include("scenario.jl")

end # module
