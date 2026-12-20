# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Builds the documentation into docs/build:
#     julia --project=docs -e 'using Pkg; Pkg.instantiate()'
#     julia --project=docs docs/make.jl
# The [sources] entry in docs/Project.toml (Julia 1.11 and later) uses this checkout of
# ReconFormat. In GitHub Actions, deploydocs pushes the build to the gh-pages branch (served at
# https://reconformat.github.io/ReconFormat.jl/): pushes to main as dev/, tags vX.Y.Z as
# vX.Y.Z/ and stable/. It authenticates with GITHUB_TOKEN; anywhere else it does nothing.

using Documenter
using ReconFormat

DocMeta.setdocmeta!(ReconFormat, :DocTestSetup, :(using ReconFormat); recursive = true)

makedocs(;
    sitename = "ReconFormat.jl",
    modules = [ReconFormat],
    authors = "CAE Tech Limited",
    format = Documenter.HTML(; prettyurls = get(ENV, "CI", nothing) == "true"),
    pages = [
        "Home" => "index.md",
        "Reading files" => "reading.md",
        "Writing files" => "writing.md",
        "SciML, ModelingToolkit and Dyad" => "sciml.md",
    ],
    # Every docstring must be in the manual: a missing one fails the build
    checkdocs = :all,
)

deploydocs(;
    repo = "github.com/reconformat/ReconFormat.jl.git",
    devbranch = "main",
    push_preview = false,
)
