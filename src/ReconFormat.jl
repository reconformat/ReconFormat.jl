# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

"""
    ReconFormat

Read and write the recon simulation-results formats, wall and meld, in pure Julia.

The format is specified in recon-spec's `SPEC.md` and the normative `CLARIFICATIONS.md`
(<https://github.com/reconformat/recon-spec>).
"""
module ReconFormat

"""
    ReconFormat.version() -> VersionNumber

The version of this package, as its `Project.toml` gives it.
"""
version()::VersionNumber = something(pkgversion(@__MODULE__))

end # module
