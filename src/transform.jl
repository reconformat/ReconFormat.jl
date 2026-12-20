# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

"""
    Transform

A parsed alias transform (CLARIFICATIONS section 8): [`InvTransform`](@ref) or
[`AffTransform`](@ref). [`parse_transform`](@ref) makes one from a string,
[`apply_transform`](@ref) applies it, and [`transform_string`](@ref) writes it.
"""
abstract type Transform end

"""
    InvTransform()

The transform `inv`: negation, or logical not for booleans.
"""
struct InvTransform <: Transform end

"""
    AffTransform(scale, offset)

The transform `aff(scale,offset)`: `x*scale + offset`, in double precision (8.2).
"""
struct AffTransform <: Transform
    scale::Float64
    offset::Float64
end

# 8.1, after removing spaces. parse(Float64, ...) is the same in every locale. \A and \z, not
# ^ and $: PCRE's $ also matches before a final newline.
const NUMBER = raw"[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?"
const AFF = Regex("\\Aaff\\((" * NUMBER * "),(" * NUMBER * ")\\)\\z")

"""
    parse_transform(text::Union{AbstractString,Nothing}) -> Union{Transform,Nothing}

Parses a transform string. Returns `nothing` for no transform: `nothing` (an absent or nil
`t`), an empty string, or only spaces (8.1.4). Space characters (U+0020, and no other
whitespace) are ignored anywhere (8.1.1); numbers use `.` whatever the locale (8.1.2).

Anything else throws [`InvalidTransformError`](@ref): a reader should report it and return
the values untransformed, or refuse only that variable (8.3).

```jldoctest
julia> parse_transform("aff(2, -1.5e3)")
AffTransform(2.0, -1500.0)

julia> parse_transform(" inv ")
InvTransform()
```
"""
function parse_transform(text::Union{AbstractString,Nothing})::Union{Transform,Nothing}
    text === nothing && return nothing
    t = replace(String(text), ' ' => "")
    isempty(t) && return nothing
    t == "inv" && return InvTransform()
    m = match(AFF, t)
    m === nothing && throw(InvalidTransformError(String(text)))
    return AffTransform(parse_number(something(m[1])), parse_number(something(m[2])))
end

# A number of the 8.1 grammar as the nearest Float64, as Python's float() reads it: Julia's
# parse refuses numbers beyond Float64's range, which read as +-Inf (overflow) or +-0.0
# (underflow), so those go through a wide BigFloat.
function parse_number(s::AbstractString)::Float64
    x = tryparse(Float64, s)
    x === nothing || return x
    return Float64(setprecision(() -> parse(BigFloat, s), BigFloat, 256))
end

"""
    transform_string(t::Transform) -> String

Writes a transform in the grammar of 8.1, for writers: `"inv"`, or `"aff(S,O)"` with each
number in its shortest form that reads back as the same `Float64` (Julia's own printing, with
`.` as the decimal point). A scale or offset that is not finite throws an `ArgumentError`
(8.1.3). Writers omit `t` for no transform rather than write an empty string (8.1.4).

```jldoctest
julia> transform_string(AffTransform(0.1, 1e21))
"aff(0.1,1.0e21)"
```
"""
transform_string(::InvTransform) = "inv"

function transform_string(t::AffTransform)
    if !isfinite(t.scale) || !isfinite(t.offset)
        throw(ArgumentError("a transform's scale and offset must be finite, not $(t.scale) and $(t.offset)"))
    end
    return "aff(" * string(t.scale) * "," * string(t.offset) * ")"
end

"""
    apply_transform(t::Union{Transform,Nothing}, value)
    apply_transform(t::Union{Transform,Nothing}, column::AbstractVector)

Applies a transform to one value, or to each value of a column (8.2):

| | `Bool` | integer | float | anything else |
|---|---|---|---|---|
| `inv` | `!x` | `-x`, exactly | `-x`, same type | unchanged |
| `aff(s,o)` | unchanged | `Float64(x)*s + o` | `Float64(x)*s + o` | unchanged |

`aff` multiplies, then adds, in double precision: never `(x + o)*s`, and never fused. `inv`
negates integers exactly: an `Int64` when it holds the result, else an `Int128`
(`-typemin(Int64)`, or a `UInt64` above 2^63). A vector argument is a column, so its elements
are transformed (a `Vector{UInt8}` too); inside a column, vectors, maps, strings and `nothing`
are values of "any other type". Typed columns stay typed: `Vector{Float64}` for `aff` and for
`inv` of floats (`Float32` stays `Float32` under `inv`), `Vector{Int64}` (or `Int128` where
needed) for `inv` of integers, and a `Vector{Any}` column is mapped element by element. A
column that does not change may be returned as it is, not copied. With `t = nothing` the
value is returned unchanged.
"""
apply_transform(::Nothing, x) = x

apply_transform(t::Transform, x) = value(t, x)

# One value of a column: vectors and maps are values of "any other type" here
value(::InvTransform, x::Bool) = !x
value(::AffTransform, x::Bool) = x
value(::InvTransform, x::AbstractFloat) = -x
value(::InvTransform, x::Integer) = negate(x)
value(t::AffTransform, x::Real) = Float64(x) * t.scale + t.offset
value(::Transform, x) = x

# Exact negation: Int64 when it holds the result, else Int128
negate(x::Int64) = x == typemin(Int64) ? -Int128(x) : -x
function negate(x::Integer)
    r = -Int128(x)
    return typemin(Int64) <= r <= typemax(Int64) ? Int64(r) : r
end

apply_transform(t::Transform, v::AbstractVector) = Any[value(t, x) for x in v]
apply_transform(::Nothing, v::AbstractVector) = v

apply_transform(::InvTransform, v::AbstractVector{Bool}) = .!v
apply_transform(::AffTransform, v::AbstractVector{Bool}) = v
apply_transform(::InvTransform, v::AbstractVector{T}) where {T<:AbstractFloat} = T[-x for x in v]
apply_transform(t::AffTransform, v::AbstractVector{<:Real}) =
    Float64[Float64(x) * t.scale + t.offset for x in v]

function apply_transform(::InvTransform, v::AbstractVector{<:Integer})
    out = Vector{Int64}(undef, length(v))
    for (i, x) in enumerate(v)
        r = negate(x)
        r isa Int64 || return Int128[-Int128(y) for y in v]
        out[i] = r
    end
    return out
end
