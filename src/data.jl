# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Results held in memory before they are written (L5): ReconData and ReconDataTable, which the
# SciML/ModelingToolkit extensions build from solutions; the public functions those extensions
# add methods to; and the hooks between the extensions.

# A column of a ReconDataTable: a signal (of === nothing) or an alias of the signal `of`,
# whose values are the signal's with `transform` applied
struct ReconDataColumn
    name::String
    values::AbstractVector
    metadata::ReconDict
    of::Union{String,Nothing}
    transform::Union{String,Nothing}
end

"""
    ReconDataTable

A table of results held in memory, as [`recontable`](@ref) returns it: a Tables.jl table
(columns in order, by name) whose table and column metadata are available through DataAPI.jl
(`metadata(t, key)`, `colmetadata(t, column, key)`; `DataFrame(t)` keeps them), which
[`writerecon`](@ref) writes as the table's `tmeta` and its variables' `vmeta`.

A column may be an alias of another (`aliasof(t, name)` gives the signal, `transformof(t,
name)` the transform): its values are the signal's with the transform applied, and it is
written as an alias, stored once with its signal's data (CLARIFICATIONS 5.2).

Fields: `metadata` (a [`ReconDict`](@ref)) and `columns`.
"""
struct ReconDataTable <: Tables.AbstractColumns
    metadata::ReconDict
    columns::Vector{ReconDataColumn}
    index::Dict{String,Int}
end

function ReconDataTable(metadata::ReconDict, columns::Vector{ReconDataColumn})
    index = Dict{String,Int}()
    for (i, c) in enumerate(columns)
        haskey(index, c.name) && throw(ArgumentError("two columns are named $(repr(c.name))"))
        index[c.name] = i
    end
    for c in columns
        c.of === nothing && continue
        j = get(index, c.of, 0)
        (j == 0 || columns[j].of !== nothing) &&
            throw(ArgumentError("column $(c.name) is an alias of $(c.of), which is not a signal of the table"))
    end
    return ReconDataTable(metadata, columns, index)
end

"""
    ReconDataObject

An object of a [`ReconData`](@ref): `fields` and `metadata` (its `ometa`), both
[`ReconDict`](@ref)s.
"""
struct ReconDataObject
    fields::ReconDict
    metadata::ReconDict
end

"""
    ReconData

Results held in memory as a whole recon file, as [`recondata`](@ref) returns them: `tables`
(a vector of `name => `[`ReconDataTable`](@ref) pairs), `objects` (`name =>
`[`ReconDataObject`](@ref) pairs) and `metadata` (the file's `fmeta`, a
[`ReconDict`](@ref)). `writerecon(dest, data)` writes them.
"""
struct ReconData
    tables::Vector{Pair{String,ReconDataTable}}
    objects::Vector{Pair{String,ReconDataObject}}
    metadata::ReconDict
end

function Base.show(io::IO, d::ReconData)
    print(io, "ReconData(tables ", repr(first.(d.tables)), ", objects ", repr(first.(d.objects)), ")")
end

datacolumns(t::ReconDataTable) = getfield(t, :columns)
datacolumn(t::ReconDataTable, name::AbstractString) = datacolumns(t)[getfield(t, :index)[name]]

Tables.istable(::Type{ReconDataTable}) = true
Tables.columnaccess(::Type{ReconDataTable}) = true
Tables.columns(t::ReconDataTable) = t
Tables.columnnames(t::ReconDataTable) = Symbol[Symbol(c.name) for c in datacolumns(t)]
Tables.getcolumn(t::ReconDataTable, i::Int) = datacolumns(t)[i].values
Tables.getcolumn(t::ReconDataTable, name::Symbol) = datacolumn(t, String(name)).values
Tables.getcolumn(t::ReconDataTable, ::Type{T}, i::Int, ::Symbol) where {T} = datacolumns(t)[i].values
Tables.rowcount(t::ReconDataTable) = isempty(datacolumns(t)) ? 0 : length(datacolumns(t)[1].values)

DataAPI.metadatasupport(::Type{ReconDataTable}) = (read = true, write = false)
DataAPI.metadatakeys(t::ReconDataTable) = stringkeys(getfield(t, :metadata))
function DataAPI.metadata(t::ReconDataTable, key::AbstractString; style::Bool = false)
    v = getfield(t, :metadata)[String(key)]
    return style ? (v, :default) : v
end
function DataAPI.metadata(t::ReconDataTable, key::AbstractString, default; style::Bool = false)
    v = get(getfield(t, :metadata), String(key), default)
    return style ? (v, :default) : v
end

DataAPI.colmetadatasupport(::Type{ReconDataTable}) = (read = true, write = false)
colname(c::Union{Symbol,AbstractString}) = String(c)
colname(c::Integer) = throw(ArgumentError("columns are named by strings or Symbols"))
DataAPI.colmetadatakeys(t::ReconDataTable, col::Union{Symbol,AbstractString}) =
    stringkeys(datacolumn(t, colname(col)).metadata)
DataAPI.colmetadatakeys(t::ReconDataTable) =
    [Symbol(c.name) => stringkeys(c.metadata) for c in datacolumns(t) if !isempty(c.metadata)]
function DataAPI.colmetadata(t::ReconDataTable, col::Union{Symbol,AbstractString}, key::AbstractString;
    style::Bool = false)
    v = datacolumn(t, colname(col)).metadata[String(key)]
    return style ? (v, :default) : v
end
function DataAPI.colmetadata(t::ReconDataTable, col::Union{Symbol,AbstractString}, key::AbstractString,
    default; style::Bool = false)
    v = get(datacolumn(t, colname(col)).metadata, String(key), default)
    return style ? (v, :default) : v
end

aliasof(t::ReconDataTable, name::AbstractString) = datacolumn(t, name).of
transformof(t::ReconDataTable, name::AbstractString) = datacolumn(t, name).transform

function Base.show(io::IO, t::ReconDataTable)
    n = Tables.rowcount(t)
    print(io, "ReconDataTable(", length(datacolumns(t)), " columns, ", n, n == 1 ? " row)" : " rows)")
end

# ---------------------------------------------------------------- writing

"""
    writerecon(dest, data::ReconData; metadata = nothing, format, compress, shuffle, flushbytes) -> dest

Writes results held in memory ([`recondata`](@ref)) as a recon file: its tables (aliases as
aliases), objects and metadata. `metadata` is merged into the data's own (its keys replace
theirs); the other keyword arguments are those of `writerecon(dest, table)`.
"""
function writerecon(dest, d::ReconData; metadata = nothing, kwargs...)
    fmeta = copy(d.metadata)
    if metadata !== nothing
        m = checkmetadata(metadata, "the file")
        for (k, v) in something(m)
            fmeta[k] = v
        end
    end
    return writerecon(dest, d.tables...; metadata = nonempty(fmeta), objects = d.objects, kwargs...)
end

# ---------------------------------------------------------------- public functions of the extensions

"""
    recondata(solution; name = "solution", saveat = nothing, observed = true,
              parameters = true, strip_prefix = nothing, units = nothing,
              metadata = nothing) -> ReconData
    recondata(dyadresult; strip_prefix = :common, kwargs...) -> ReconData

Converts a SciML solution (an `ODESolution`, a DAE or SDE solution, or an `EnsembleSolution`)
to results held in memory: the table `name` with the solution's time series, an object
`"parameters"`, a table per parameter time series, and the file's metadata. See
[SciML, ModelingToolkit and Dyad](@ref sciml) for what is written.

`strip_prefix` removes a leading component path from every name (`"model"`), or with
`:common` the components every variable and parameter is in. `units` (a dictionary from
names, as written, to units) gives or replaces variables' and parameters' units.

A Dyad analysis result (a `TransientAnalysisSolution`, ...) is converted through its
ModelingToolkit solution (DyadInterface's `rebuild_sol`), by default without the common
`model.` prefix, with the analysis in the file's metadata (`"dyad"`).

Its methods are in the package extension `ReconFormatSciMLExt`, loaded with SciMLBase,
SymbolicIndexingInterface and RecursiveArrayTools (which OrdinaryDiffEq and ModelingToolkit
load). `writerecon(dest, solution; kwargs...)` writes what this returns.
"""
function recondata end

"""
    recontable(solution; kwargs...) -> ReconDataTable

The main table of [`recondata`](@ref)`(solution; kwargs...)`: the solution's time series as a
Tables.jl table with metadata, e.g. for `DataFrame(recontable(sol))`.
"""
function recontable end

"""
    todiffeqarray(x; tablename = nothing, time = "time") -> DiffEqArray

A recon table as a RecursiveArrayTools `DiffEqArray`: a time series indexed by the table's
variable names (`A[:x]`, `A[Symbol("capacitor.v")]`) and, when the file has an object
`"parameters"`, with its numeric fields as named parameters. `x` is a path or URL, an open
file ([`openrecon`](@ref)), a table of one, a [`ReconData`](@ref), a
[`ReconDataTable`](@ref), or any Tables.jl table. `tablename` picks the table of a file (by
default the first); `time` names the time column (when there is none, the first column is
time). Columns that are not all real numbers are left out. Repeated time stamps (events) are
kept.

Its method is in the package extension `ReconFormatSciMLExt`.
"""
function todiffeqarray end

"""
    interpolant(x, name; kind = :linear, tablename = nothing, time = "time",
                duplicates = :last, kwargs...)

A DataInterpolations.jl interpolant of the variable `name` of a recon table over time, e.g.
to drive a model with recorded data. `x` is what [`todiffeqarray`](@ref) takes. `kind` is
`:linear`, `:constant`, `:quadratic`, `:cubic` (a cubic spline), `:akima` or `:pchip`; other
keyword arguments (such as `extrapolation`) are passed to the interpolant's constructor.

Repeated time stamps (a solution saved at an event has the time before and after it) are
reduced to one: by default the last value (`duplicates = :last`, right-continuous, the value
after the event), or the first (`:first`).

Its method is in the package extension `ReconFormatDataInterpolationsExt`.
"""
function interpolant end

"""
    interpolants(x; kind = :linear, tablename = nothing, time = "time", kwargs...) -> ReconDict

[`interpolant`](@ref)s of every variable of a recon table but time, by name, in the table's
order.
"""
function interpolants end

const EXTENSION_HINTS = Dict{Symbol,Tuple{Symbol,String}}(
    :recondata => (:ReconFormatSciMLExt, "SciMLBase, SymbolicIndexingInterface and RecursiveArrayTools"),
    :recontable => (:ReconFormatSciMLExt, "SciMLBase, SymbolicIndexingInterface and RecursiveArrayTools"),
    :todiffeqarray => (:ReconFormatSciMLExt, "SciMLBase, SymbolicIndexingInterface and RecursiveArrayTools"),
    :interpolant => (:ReconFormatDataInterpolationsExt, "DataInterpolations"),
    :interpolants => (:ReconFormatDataInterpolationsExt, "DataInterpolations"),
)

# A MethodError of a function whose methods come from an extension not loaded says what to load
function extension_hint(io::IO, exc::MethodError, _argtypes, _kwargs)
    f = exc.f
    (f isa Function && parentmodule(f) === ReconFormat) || return nothing
    hint = get(EXTENSION_HINTS, nameof(f), nothing)
    hint === nothing && return nothing
    ext, packages = hint
    if Base.get_extension(ReconFormat, ext) === nothing
        print(io, "\n$(nameof(f)) is defined by the extension $ext, which is loaded with $packages: ",
            "load them first (e.g. `using OrdinaryDiffEq` or `using ModelingToolkit` brings the SciML ones).")
    end
    return nothing
end

function __init__()
    Base.Experimental.register_error_hint(extension_hint, MethodError)
    return nothing
end

# ---------------------------------------------------------------- hooks between the extensions

# Methods for a system type (ReconFormatMTKExt adds ModelingToolkit's); `sys` is the solution's
# symbolic system, or nothing.

# Metadata of a variable or parameter (units, desc, ...), as vmeta
symbolmeta(_sys, _sym) = ReconDict()
# The system's name, or nothing
systemname(_sys) = nothing
# Whether a parameter is written in the "parameters" object
keepparameter(_sys, _sym) = true
# Observed variables that are an unknown times a constant plus a constant: a dictionary from
# the observed symbol to (unknown, scale, offset)
observedaliases(_sys) = Dict{Any,Tuple{Any,Float64,Float64}}()

# A unit as written in vmeta: strings as they are; otherwise printed (DynamicQuantities and
# Unitful print `1.0 m s⁻¹` and `m s^-1`) and rewritten in Modelica's syntax (`m/s`, `kg.m2`,
# `W/(m2.K)`); a scaled unit that is not a symbolic one (`1000.0 m`) is kept as printed
const SUPERSCRIPT_DIGITS = Dict('⁰' => '0', '¹' => '1', '²' => '2', '³' => '3', '⁴' => '4',
    '⁵' => '5', '⁶' => '6', '⁷' => '7', '⁸' => '8', '⁹' => '9', '⁻' => '-')

function unitstring(u)::Union{String,Nothing}
    u === nothing && return nothing
    if u isa AbstractString
        s = strip(u)
        return isempty(s) ? nothing : String(s)
    end
    printed = strip(string(u))
    isempty(printed) && return nothing
    tokens = split(printed)
    scale = tryparse(Float64, first(tokens))
    if scale !== nothing
        scale == 1 || return String(printed)
        popfirst!(tokens)
    end
    num = String[]
    den = String[]
    for tok in tokens
        m = match(r"^([^\s\^⁰¹²³⁴⁵⁶⁷⁸⁹⁻]+)(?:\^\(?(-?\d+)\)?|(⁻?[⁰¹²³⁴⁵⁶⁷⁸⁹]+))?$", tok)
        m === nothing && return String(printed)
        base, ascii, super = m.captures
        base === nothing && return String(printed)
        e = if ascii !== nothing
            parse(Int, ascii)
        elseif super !== nothing
            parse(Int, map(c -> SUPERSCRIPT_DIGITS[c], super))
        else
            1
        end
        e == 0 && continue
        push!(e > 0 ? num : den, abs(e) == 1 ? String(base) : string(base, abs(e)))
    end
    n = isempty(num) ? "1" : join(num, ".")
    isempty(den) && return n
    return string(n, "/", length(den) == 1 ? den[1] : string("(", join(den, "."), ")"))
end

# ---------------------------------------------------------------- reading back

# A table's time series for todiffeqarray and the interpolants: (time name, time values, names,
# columns, parameters). Columns not all real numbers are left out.
function timeseries(x; tablename::Union{AbstractString,Nothing} = nothing, time::AbstractString = "time")
    if x isa AbstractString
        return openrecon(r -> timeseries(r; tablename, time), x)
    elseif x isa ReconFile
        t = tablename === nothing ? first(x.tables) : table(x, tablename)
        params = "parameters" in objectnames(x) ? fields(object(x, "parameters")) : ReconDict()
        return timeseries_columns(Tables.columns(t), time, params)
    elseif x isa ReconData
        isempty(x.tables) && throw(ArgumentError("the data have no table"))
        t = tablename === nothing ? last(first(x.tables)) :
            last(x.tables[something(findfirst(p -> first(p) == tablename, x.tables), 0)])
        i = findfirst(p -> first(p) == "parameters", x.objects)
        return timeseries_columns(t, time, i === nothing ? ReconDict() : last(x.objects[i]).fields)
    elseif x isa ReconTable
        cols = Tables.columns(x)
        return timeseries_columns(cols, time, ReconDict())
    else
        Tables.istable(x) || throw(ArgumentError("a $(typeof(x)) is not a recon file, table or Tables.jl table"))
        return timeseries_columns(Tables.columns(x), time, ReconDict())
    end
end

function timeseries_columns(cols, time::AbstractString, params::ReconDict)
    names = String[String(n) for n in Tables.columnnames(cols)]
    isempty(names) && throw(ArgumentError("the table has no columns"))
    ti = something(findfirst(==(time), names), 1)
    tv = realcolumn(Tables.getcolumn(cols, Symbol(names[ti])))
    tv === nothing && throw(ArgumentError("the time column $(names[ti]) is not all real numbers"))
    outnames = String[]
    outcols = Vector{Vector{Float64}}()
    for (i, n) in enumerate(names)
        i == ti && continue
        c = realcolumn(Tables.getcolumn(cols, Symbol(n)))
        c === nothing && continue
        push!(outnames, n)
        push!(outcols, c)
    end
    ps = ReconDict()
    for (k, v) in params
        k isa String && v isa Real && !(v isa Bool) && (ps[k] = Float64(v))
    end
    return (names[ti], tv, outnames, outcols, ps)
end

realcolumn(c::AbstractVector{<:Real}) = Vector{Float64}(c)
realcolumn(c::AbstractVector) = all(v -> v isa Real, c) ? Float64[v for v in c] : nothing
