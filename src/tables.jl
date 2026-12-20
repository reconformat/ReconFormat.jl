# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Every table is a Tables.jl column source

"""
    ReconColumns <: Tables.AbstractColumns

What `Tables.columns(table)` gives for a [`ReconTable`](@ref): the table's available variables
(see [`isavailable`](@ref)) read and transformed, by name (`Symbol`) and position. A Tables.jl
column table itself, so `DataFrame(Tables.columns(t))` works as `DataFrame(t)` does.
"""
struct ReconColumns <: Tables.AbstractColumns
    names::Vector{Symbol}
    columns::Vector{AbstractVector}
    lookup::Dict{Symbol,Int}
end

Tables.istable(::Type{<:ReconTable}) = true
Tables.columnaccess(::Type{<:ReconTable}) = true

function Tables.columns(t::ReconTable)
    vs = String[v for v in t.variables if isavailable(t, v)]
    columns = readcolumns(t, vs)
    if !isempty(columns) && any(c -> length(c) != length(columns[1]), columns)
        throw_format(:column, "the columns of table $(t.name) differ in length (5.3.4)")
    end
    names = Symbol.(vs)
    return ReconColumns(names, columns, Dict(n => i for (i, n) in enumerate(names)))
end

Tables.columnnames(c::ReconColumns) = getfield(c, :names)
Tables.getcolumn(c::ReconColumns, i::Int) = getfield(c, :columns)[i]
Tables.getcolumn(c::ReconColumns, name::Symbol) = getfield(c, :columns)[getfield(c, :lookup)[name]]
Tables.schema(c::ReconColumns) = Tables.Schema(getfield(c, :names), map(eltype, getfield(c, :columns)))
