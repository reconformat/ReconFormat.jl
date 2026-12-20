# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Dyad analysis results (L6). Dyad (JuliaHub) is not in the General registry and is not openly
# licensed, so ReconFormat does not depend on it in any way: a result is recognised at run time
# as an object of a type from the loaded DyadInterface package (by its UUID), and converted
# through DyadInterface's own rebuild_sol, which gives the ModelingToolkit solution.

const DYADINTERFACE = Base.PkgId(Base.UUID("99806f68-afab-45ca-9d8c-ceff6bc61f54"), "DyadInterface")

# DyadInterface's module when it is loaded, else nothing
dyadinterface() = Base.root_module_exists(DYADINTERFACE) ? Base.root_module(DYADINTERFACE) : nothing

# Whether x is a Dyad analysis result: an object of a type defined in DyadInterface that its
# rebuild_sol takes (an analysis spec is not one)
function isdyadresult(x)
    m = dyadinterface()
    m === nothing && return false
    Base.moduleroot(parentmodule(typeof(x))) === m || return false
    isdefined(m, :rebuild_sol) || return false
    return hasmethod(getproperty(m, :rebuild_sol), Tuple{typeof(x)})
end

dyadsolution(x) = Base.invokelatest(getproperty(something(dyadinterface()), :rebuild_sol), x)

dyadvalue(v::Union{Real,AbstractString}) = v
dyadvalue(v::Symbol) = String(v)
dyadvalue(v) = nothing

# fmeta "dyad": the result's type and the analysis spec's scalar fields (stop, alg, abstol, ...)
function dyadmeta(x)::ReconDict
    m = ReconDict("analysis" => string(nameof(typeof(x))))
    spec = hasproperty(x, :spec) ? getproperty(x, :spec) : nothing
    if spec !== nothing
        m["spec"] = string(nameof(typeof(spec)))
        for f in propertynames(spec)
            v = dyadvalue(getproperty(spec, f))
            v === nothing || (m[String(f)] = v)
        end
    end
    return m
end

# Dyad's analyses hold the model as a subsystem named `model`: its names lose that prefix (a
# name not starting with `model.` is kept whole)
function dyaddata(x; strip_prefix = "model", metadata = nothing, kwargs...)
    sol = dyadsolution(x)
    fmeta = ReconDict("dyad" => dyadmeta(x))
    if metadata !== nothing
        for (k, v) in pairs(metadata)
            fmeta[String(k)] = v
        end
    end
    return Base.invokelatest(recondata, sol; strip_prefix, metadata = fmeta, kwargs...)
end

# The public functions take a Dyad result as they take its solution (ReconFormatSciMLExt has
# the methods for solutions); anything else is a MethodError, with the extension hint
function recondata(x; kwargs...)
    isdyadresult(x) && return dyaddata(x; kwargs...)
    throw(MethodError(recondata, (x,)))
end

function recontable(x; kwargs...)
    isdyadresult(x) && return last(first(dyaddata(x; kwargs...).tables))
    throw(MethodError(recontable, (x,)))
end

# writerecon(dest, result): writer keywords to the writer, the others to the conversion
const WRITER_KEYWORDS = (:format, :compress, :shuffle, :flushbytes)

function writedyad(dest, x; kwargs...)
    w = (; (k => v for (k, v) in pairs(kwargs) if k in WRITER_KEYWORDS)...)
    c = (; (k => v for (k, v) in pairs(kwargs) if !(k in WRITER_KEYWORDS))...)
    return writerecon(dest, dyaddata(x; c...); w...)
end
