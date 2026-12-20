# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# SciML solutions to recon and back (L5): names, values, parameters and metadata through
# SymbolicIndexingInterface, so any solution with a symbolic system (ModelingToolkit's, a
# SymbolCache) gets its names; ReconFormatMTKExt adds ModelingToolkit's metadata.

module ReconFormatSciMLExt

using ReconFormat
using ReconFormat: ReconDataColumn, ReconDict, symbolmeta, systemname, keepparameter,
    observedaliases, timeseries, transform_string, unitstring, datacolumns, AffTransform, InvTransform
import ReconFormat: recondata, recontable, todiffeqarray, writerecon
import RecursiveArrayTools
import SciMLBase
import SymbolicIndexingInterface as SII

const Solution = SciMLBase.AbstractTimeseriesSolution

# ---------------------------------------------------------------- names

# The name of a symbol as written: ModelingToolkit's `₊` separators become `.`; no `(t)`
rawname(x) = SII.hasname(x) ? string(SII.getname(x)) : string(x)

function columnname(raw::AbstractString, prefix::Union{String,Nothing})
    s = replace(raw, '₊' => '.')
    if prefix !== nothing && startswith(s, prefix * ".") && length(s) > length(prefix) + 1
        s = s[nextind(s, lastindex(prefix) + 1):end]
    end
    return s
end

function component(name::AbstractString)
    # The parent path, from before any index ("a.b[1]" is in "a")
    base = something(findfirst('[', name), lastindex(name) + 1)
    head = name[1:prevind(name, base)]
    i = findlast('.', head)
    return i === nothing ? nothing : head[1:prevind(head, i)]
end

normprefix(::Nothing) = nothing
normprefix(p::AbstractString) = isempty(p) ? nothing : String(rstrip(p, '.'))
normprefix(p::Symbol) = p === :common ? :common : normprefix(String(p))

# strip_prefix = :common: the components every variable and parameter is in (the "model" of
# a Dyad analysis, whose system holds the model as a subsystem), or nothing
function commonprefix(sol, sys)
    common = nothing
    syms = Any[]
    append!(syms, SII.all_variable_symbols(sol))
    for p in SII.parameter_symbols(sol)
        keepparameter(sys, p) && push!(syms, p)
    end
    for x in syms
        c = component(columnname(rawname(x), nothing))
        c === nothing && return nothing
        parts = split(c, '.')
        if common === nothing
            common = parts
        else
            n = 0
            while n < min(length(common), length(parts)) && common[n+1] == parts[n+1]
                n += 1
            end
            common = common[1:n]
        end
        isempty(common) && return nothing
    end
    return common === nothing ? nothing : join(common, ".")
end

resolveprefix(sol, sys, p) = p === :common ? commonprefix(sol, sys) : p

# units = Dict(name => unit), by the names as written: replaces the variables' and parameters'
# units (Dyad, for one, does not attach units to the ModelingToolkit variables)
function applyunits!(tables, objects, units)
    units === nothing && return nothing
    given = Dict{String,String}()
    for (k, v) in pairs(units)
        u = unitstring(v)
        u === nothing || (given[String(k)] = u)
    end
    isempty(given) && return nothing
    for (_, t) in tables, c in datacolumns(t)
        u = get(given, c.name, nothing)
        u === nothing || (c.metadata["units"] = u)
    end
    for (_, o) in objects
        for k in keys(o.fields)
            u = get(given, k, nothing)
            u === nothing && continue
            haskey(o.metadata, "units") || (o.metadata["units"] = ReconDict())
            o.metadata["units"][k] = u
        end
    end
    return nothing
end

# ---------------------------------------------------------------- the system

function systemof(sol)
    prob = sol.prob
    f = prob isa SciMLBase.AbstractSciMLProblem && hasproperty(prob, :f) ? prob.f : nothing
    f isa SciMLBase.AbstractSciMLFunction && SciMLBase.has_sys(f) || return nothing
    return f.sys
end

# ---------------------------------------------------------------- columns

# Values at each time of several symbols: a vector (over time) of vectors
function evaluate(sol, syms, saveat)
    isempty(syms) && return Vector{Any}[]
    if saveat === nothing
        return SII.getsym(sol, syms)(sol)
    else
        return sol(saveat; idxs = syms).u
    end
end

# A column for each symbol, arrays expanded into a column per element (name[i] / name[i,j])
function addcolumns!(out, names, metas, rows, n::Int, k::Int, name::String, meta::ReconDict)
    col = [r[k] for r in rows]
    if eltype(col) <: Number || all(v -> v isa Number, col)
        push!(out, col)
        push!(names, name)
        push!(metas, meta)
    elseif !isempty(col) && all(v -> v isa AbstractArray{<:Number} && size(v) == size(col[1]), col)
        for I in CartesianIndices(col[1])
            push!(out, [v[I] for v in col])
            push!(names, string(name, "[", join(Tuple(I), ","), "]"))
            push!(metas, copy(meta))
        end
    else
        @warn "recondata: $name is left out: its values are not numbers"
    end
    return nothing
end

function variablemeta(sys, sym, raw::String, name::String, kind::String)
    m = ReconDict()
    for (k, v) in symbolmeta(sys, sym)
        m[k] = v
    end
    m["kind"] = kind
    c = component(name)
    c === nothing || (m["component"] = c)
    m["symbol"] = raw
    return m
end

function maintable(sol, sys, saveat, observed::Bool, prefix)
    columns = ReconDataColumn[]
    ts = saveat === nothing ? collect(sol.t) : collect(saveat)
    tmeta = ReconDict("desc" => "Time")
    ivs = SII.independent_variable_symbols(sol)
    if !isempty(ivs)
        iv = first(ivs)
        for (k, v) in symbolmeta(sys, iv)
            k == "desc" || (tmeta[k] = v)
        end
        tmeta["symbol"] = rawname(iv)
    end
    push!(columns, ReconDataColumn("time", ts, tmeta, nothing, nothing))

    vars = collect(SII.variable_symbols(sol))
    ss = SciMLBase.get_saved_subsystem(sol)
    first_u = isempty(sol.u) ? nothing : first(sol.u)
    if ss !== nothing
        # save_idxs: only the states saved are written; observed variables could depend on
        # states that were not saved, so they are left out
        saved = Set(keys(ss.state_map))
        vars = [v for v in vars if SII.variable_index(sol, v) in saved]
        observed = false
    elseif isempty(vars) || (first_u isa AbstractArray && length(first_u) != length(vars))
        return unnamedtable(sol, ts, saveat, columns)
    end

    obs = Any[]
    if observed && sys !== nothing
        known = Set{Any}(vars)
        obs = [o for o in SII.all_variable_symbols(sol) if !(o in known)]
    end

    # Unknowns
    names = String[]
    metas = ReconDict[]
    vals = AbstractVector[]
    rows = evaluate(sol, vars, saveat)
    written = Dict{Any,String}()
    for (k, v) in enumerate(vars)
        raw = rawname(v)
        name = columnname(raw, prefix)
        before = length(names)
        addcolumns!(vals, names, metas, rows, length(ts), k, name, variablemeta(sys, v, raw, name, "unknown"))
        length(names) == before + 1 && names[end] == name && (written[v] = name)
    end

    # Observed: aliases of a written unknown are stored as aliases; the rest evaluated
    aliases = observed ? observedaliases(sys) : Dict{Any,Tuple{Any,Float64,Float64}}()
    aliascols = ReconDataColumn[]
    evaluated = Any[]
    for o in obs
        a = get(aliases, o, nothing)
        if a !== nothing && haskey(written, a[1])
            raw = rawname(o)
            name = columnname(raw, prefix)
            signal = written[a[1]]
            scale, offset = a[2], a[3]
            t = scale == 1 && offset == 0 ? nothing :
                scale == -1 && offset == 0 ? "inv" : transform_string(AffTransform(scale, offset))
            base = vals[findfirst(==(signal), names)]
            values = t === nothing ? copy(base) : apply_transform(parse_transform(t), base)
            push!(aliascols, ReconDataColumn(name, values, variablemeta(sys, o, raw, name, "observed"), signal, t))
        else
            push!(evaluated, o)
        end
    end
    orows = evaluate(sol, evaluated, saveat)
    for (k, o) in enumerate(evaluated)
        raw = rawname(o)
        name = columnname(raw, prefix)
        addcolumns!(vals, names, metas, orows, length(ts), k, name, variablemeta(sys, o, raw, name, "observed"))
    end
    for (n, v, m) in zip(names, vals, metas)
        push!(columns, ReconDataColumn(n, v, m, nothing, nothing))
    end
    append!(columns, aliascols)
    return columns
end

# A solution without names (no symbolic system): u, or u[i] for each element of the state
function unnamedtable(sol, ts, saveat, columns)
    us = saveat === nothing ? sol.u : sol(saveat).u
    isempty(us) && return columns
    if first(us) isa Number
        push!(columns, ReconDataColumn("u", collect(us), ReconDict("kind" => "unknown"), nothing, nothing))
    else
        for I in CartesianIndices(first(us))
            name = string("u[", join(Tuple(I), ","), "]")
            push!(columns, ReconDataColumn(name, [u[I] for u in us], ReconDict("kind" => "unknown"), nothing, nothing))
        end
    end
    return columns
end

# ---------------------------------------------------------------- parameters

# A parameter's value as written: numbers, strings and vectors of numbers; other values
# (functions, structs, matrices) are left out
parametervalue(v::Union{Real,AbstractString}) = v
parametervalue(v::Symbol) = String(v)
parametervalue(v::AbstractVector{<:Real}) = collect(v)
parametervalue(v) = nothing

function parametersobject(sol, sys, prefix)
    fields = ReconDict()
    units = ReconDict()
    descs = ReconDict()
    for p in SII.parameter_symbols(sol)
        keepparameter(sys, p) || continue
        SII.is_timeseries_parameter(sol, p) && continue
        v = try
            parametervalue(SII.getp(sol, p)(sol))
        catch
            nothing
        end
        v === nothing && continue
        name = columnname(rawname(p), prefix)
        fields[name] = v
        m = symbolmeta(sys, p)
        haskey(m, "units") && (units[name] = m["units"])
        haskey(m, "desc") && (descs[name] = m["desc"])
    end
    meta = ReconDict()
    isempty(units) || (meta["units"] = units)
    isempty(descs) || (meta["desc"] = descs)
    return fields, meta
end

# Parameters changed by callbacks (time series parameters): a table per time series, with its
# own time
function discretetables(sol, sys, prefix, name)
    out = Pair{String,ReconDataTable}[]
    discretes = hasproperty(sol, :discretes) ? sol.discretes : nothing
    discretes === nothing && return out
    groups = Dict{Any,Vector{Any}}()
    order = Any[]
    for p in SII.parameter_symbols(sol)
        keepparameter(sys, p) || continue
        SII.is_timeseries_parameter(sol, p) || continue
        idx = SII.timeseries_parameter_index(sol, p)
        idx === nothing && continue
        k = idx.timeseries_idx
        haskey(groups, k) || (groups[k] = Any[]; push!(order, k))
        push!(groups[k], (p, idx))
    end
    for k in order
        ts = collect(SII.current_time(discretes[k]))
        cols = ReconDataColumn[ReconDataColumn("time", ts, ReconDict("desc" => "Time"), nothing, nothing)]
        for (p, idx) in groups[k]
            raw = rawname(p)
            n = columnname(raw, prefix)
            values = collect(discretes[idx])
            all(v -> v isa Number, values) || continue
            push!(cols, ReconDataColumn(n, values, variablemeta(sys, p, raw, n, "discrete"), nothing, nothing))
        end
        length(cols) > 1 && push!(out, "$(name)_discretes_$k" => ReconDataTable(ReconDict(), cols))
    end
    return out
end

# ---------------------------------------------------------------- metadata

function filemeta(sol, sys)
    m = ReconDict("generator" => "ReconFormat.jl", "generator_version" => string(ReconFormat.version()))
    s = systemname(sys)
    s === nothing || (m["system"] = s)
    m["problem"] = string(nameof(typeof(sol.prob)))
    alg = hasproperty(sol, :alg) ? sol.alg : nothing
    alg === nothing || (m["alg"] = string(nameof(typeof(alg))))
    m["retcode"] = string(sol.retcode)
    stats = hasproperty(sol, :stats) ? sol.stats : nothing
    if stats !== nothing
        st = ReconDict()
        for f in fieldnames(typeof(stats))
            v = getfield(stats, f)
            v isa Real && (st[String(f)] = v)
        end
        isempty(st) || (m["stats"] = st)
    end
    return m
end

# ---------------------------------------------------------------- the public functions

function recondata(sol::Solution; name::AbstractString = "solution", saveat = nothing,
    observed::Bool = true, parameters::Bool = true, strip_prefix = nothing, units = nothing,
    metadata = nothing)
    return solutiondata(sol, String(name), "parameters", saveat, observed, parameters,
        normprefix(strip_prefix), units, metadata)
end

function solutiondata(sol, name::String, objname::String, saveat, observed, parameters, prefix, units, metadata)
    sys = systemof(sol)
    prefix = resolveprefix(sol, sys, prefix)
    tables = Pair{String,ReconDataTable}[name => ReconDataTable(ReconDict(), maintable(sol, sys, saveat, observed, prefix))]
    append!(tables, discretetables(sol, sys, prefix, name))
    objects = Pair{String,ReconDataObject}[]
    if parameters
        fields, meta = parametersobject(sol, sys, prefix)
        isempty(fields) || push!(objects, objname => ReconDataObject(fields, meta))
    end
    applyunits!(tables, objects, units)
    fmeta = filemeta(sol, sys)
    if metadata !== nothing
        for (k, v) in pairs(metadata)
            fmeta[String(k)] = v
        end
    end
    return ReconData(tables, objects, fmeta)
end

function recondata(sol::SciMLBase.AbstractEnsembleSolution; name::AbstractString = "solution",
    saveat = nothing, observed::Bool = true, parameters::Bool = true, strip_prefix = nothing,
    units = nothing, metadata = nothing)
    tables = Pair{String,ReconDataTable}[]
    objects = Pair{String,ReconDataObject}[]
    fmeta = ReconDict()
    for (i, s) in enumerate(sol.u)
        s isa Solution || throw(ArgumentError("trajectory $i of the ensemble is a $(typeof(s)), not a time series solution"))
        d = solutiondata(s, "$(name)_$i", "parameters_$i", saveat, observed, parameters,
            normprefix(strip_prefix), units, nothing)
        append!(tables, d.tables)
        append!(objects, d.objects)
        if i == 1
            for (k, v) in d.metadata
                k == "retcode" || k == "stats" || (fmeta[k] = v)
            end
        end
    end
    fmeta["trajectories"] = length(sol.u)
    if metadata !== nothing
        for (k, v) in pairs(metadata)
            fmeta[String(k)] = v
        end
    end
    return ReconData(tables, objects, fmeta)
end

recontable(sol::Union{Solution,SciMLBase.AbstractEnsembleSolution}; kwargs...) =
    last(first(recondata(sol; kwargs...).tables))

const WRITE_KEYS = (:format, :compress, :shuffle, :flushbytes)

function writerecon(dest, sol::Union{Solution,SciMLBase.AbstractEnsembleSolution}; kwargs...)
    w = (; (k => v for (k, v) in pairs(kwargs) if k in WRITE_KEYS)...)
    c = (; (k => v for (k, v) in pairs(kwargs) if !(k in WRITE_KEYS))...)
    return writerecon(dest, recondata(sol; c...); w...)
end

# ---------------------------------------------------------------- back

function todiffeqarray(x; tablename = nothing, time::AbstractString = "time")
    tname, t, names, cols, ps = timeseries(x; tablename, time)
    u = [Float64[c[i] for c in cols] for i in eachindex(t)]
    variables = Symbol.(names)
    if isempty(ps)
        return RecursiveArrayTools.DiffEqArray(u, t; variables, independent_variables = [Symbol(tname)])
    end
    p = Float64[v for v in values(ps)]
    return RecursiveArrayTools.DiffEqArray(u, t, p; variables, parameters = Symbol.(collect(keys(ps))),
        independent_variables = [Symbol(tname)])
end

end # module
