# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

"""
    ReconFormat

Read and write the recon simulation-results formats, wall and meld, in pure Julia.

The format is specified in recon-spec's `SPEC.md` and the normative `CLARIFICATIONS.md`
(<https://github.com/reconformat/recon-spec>).
"""
module ReconFormat

import Downloads
import Mmap

export ReconError, ReconFormatError, InvalidTransformError, HttpError, SourceChangedError
export ReconDict
export ByteSource, BytesSource, IOSource, URLSource, bytesource, readexactly, sourcesize
export Transform, InvTransform, AffTransform, parse_transform, apply_transform, transform_string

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

end # module
