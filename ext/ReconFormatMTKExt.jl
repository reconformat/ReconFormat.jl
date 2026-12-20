# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# ModelingToolkit's metadata in recon (L5): units, descriptions, bounds and inputs/outputs of
# variables and parameters into vmeta; the system's name; observed variables that are an
# unknown scaled and offset, written as aliases. Triggered by ModelingToolkitBase, which
# ModelingToolkit 11 is built on, so it serves both.

module ReconFormatMTKExt

using ReconFormat: ReconDict, unitstring
import ReconFormat: symbolmeta, systemname, keepparameter, observedaliases
import ModelingToolkitBase as MTKB
import SymbolicIndexingInterface as SII

const Symbolics = MTKB.Symbolics

# Metadata getters throw for things that are not symbolic variables (a constant, a function)
attempt(f, x, default) = try
    f(x)
catch
    default
end

function symbolmeta(::MTKB.AbstractSystem, x)
    m = ReconDict()
    u = unitstring(attempt(MTKB.getunit, x, nothing))
    u === nothing || (m["units"] = u)
    d = attempt(MTKB.getdescription, x, "")
    d isa AbstractString && !isempty(d) && (m["desc"] = String(d))
    if attempt(MTKB.hasbounds, x, false) === true
        lo, hi = MTKB.getbounds(x)
        lo isa Real && isfinite(lo) && (m["min"] = lo)
        hi isa Real && isfinite(hi) && (m["max"] = hi)
    end
    if attempt(MTKB.isinput, x, false) === true
        m["causality"] = "input"
    elseif attempt(MTKB.isoutput, x, false) === true
        m["causality"] = "output"
    end
    return m
end

systemname(sys::MTKB.AbstractSystem) = string(nameof(sys))

# Initial(x), the parameters ModelingToolkit adds for initial values, are not the model's
keepparameter(::MTKB.AbstractSystem, p) = !attempt(MTKB.isinitial, p, false)

constant(x) = (v = Symbolics.value(x); v isa Real && isfinite(v) ? Float64(v) : nothing)

function observedaliases(sys::MTKB.AbstractSystem)
    out = Dict{Any,Tuple{Any,Float64,Float64}}()
    for eq in attempt(MTKB.observed, sys, ())
        try
            vars = Symbolics.get_variables(eq.rhs)
            length(vars) == 1 || continue
            b = only(vars)
            SII.is_variable(sys, b) || continue
            a, c, linear = Symbolics.linear_expansion(eq.rhs, b)
            linear || continue
            scale, offset = constant(a), constant(c)
            (scale === nothing || offset === nothing || scale == 0) && continue
            out[eq.lhs] = (b, scale, offset)
        catch
            continue
        end
    end
    return out
end

end # module
