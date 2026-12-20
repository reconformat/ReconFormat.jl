# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Recon tables as DataInterpolations.jl interpolants (L5), e.g. to drive a model with data

module ReconFormatDataInterpolationsExt

using ReconFormat
using ReconFormat: ReconDict, timeseries
import ReconFormat: interpolant, interpolants
import DataInterpolations

const KINDS = Dict{Symbol,Any}(
    :linear => DataInterpolations.LinearInterpolation,
    :constant => DataInterpolations.ConstantInterpolation,
    :quadratic => DataInterpolations.QuadraticInterpolation,
    :cubic => DataInterpolations.CubicSpline,
    :akima => DataInterpolations.AkimaInterpolation,
    :pchip => DataInterpolations.PCHIPInterpolation,
)

# The rows kept when time stamps repeat: the last (or first) of each run of equal times
function keptrows(t::Vector{Float64}, duplicates::Symbol)
    duplicates in (:last, :first) || throw(ArgumentError("duplicates is :last or :first, not $(repr(duplicates))"))
    keep = Int[]
    for i in eachindex(t)
        if !isempty(keep) && t[i] == t[keep[end]]
            duplicates === :last && (keep[end] = i)
        else
            push!(keep, i)
        end
    end
    return keep
end

function build(kind::Symbol, u::Vector{Float64}, t::Vector{Float64}, kwargs)
    ctor = get(KINDS, kind, nothing)
    ctor === nothing && throw(ArgumentError("kind is one of $(join(repr.(sort!(collect(keys(KINDS)))), ", ")), not $(repr(kind))"))
    return ctor(u, t; kwargs...)
end

function interpolant(x, name::AbstractString; kind::Symbol = :linear, tablename = nothing,
    time::AbstractString = "time", duplicates::Symbol = :last, kwargs...)
    _, t, names, cols, _ = timeseries(x; tablename, time)
    i = findfirst(==(name), names)
    i === nothing && throw(KeyError(name))
    keep = keptrows(t, duplicates)
    return build(kind, cols[i][keep], t[keep], kwargs)
end

function interpolants(x; kind::Symbol = :linear, tablename = nothing, time::AbstractString = "time",
    duplicates::Symbol = :last, kwargs...)
    _, t, names, cols, _ = timeseries(x; tablename, time)
    keep = keptrows(t, duplicates)
    out = ReconDict()
    for (n, c) in zip(names, cols)
        out[n] = build(kind, c[keep], t[keep], kwargs)
    end
    return out
end

end # module
