# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# wall2meld, and the Tables.jl sink: any table written as a recon table (L4)

nonempty(m::ReconDict) = isempty(m) ? nothing : m

"""
    wall2meld(wall, dest; compress = :none, shuffle = compress !== :none) -> nothing

Converts a wall to a meld: the same tables, signals, aliases, objects and metadata. `wall` is a
[`Wall`](@ref) or anything [`openwall`](@ref) opens (then closed after); `dest` and the keyword
arguments are [`MeldWriter`](@ref)'s. A wall still being written gives the rows complete so far.

Signals keep the types they were stored with: integers stay integers and float 32 stays float
32, even in a column whose other values are of another type. Aliases are stored once, as their
signal's block with their transform (CLARIFICATIONS 5.3.3). An alias that cannot be stored so
is left out with a warning: one of a name that is not a signal (5.2.1), or with a transform
that is not valid (8.1). An object holds its field entries merged (5.1.5).
"""
function wall2meld(wall, dest; kwargs...)
    wall isa Wall && return wall2meld!(wall, dest; kwargs...)
    return openwall(w -> wall2meld!(w, dest; kwargs...), wall)
end

function wall2meld!(wall::Wall, dest; compress::Symbol = :none, shuffle::Bool = compress !== :none)
    MeldWriter(dest; metadata = nonempty(wall.metadata), compress, shuffle) do m
        writers = MeldTableWriter[]
        for table in wall.tables
            t = addtable!(m, table.name; metadata = nonempty(table.metadata))
            for s in table.signals
                addsignal!(t, s; metadata = nonempty(variablemetadata(table, s)))
            end
            for a in table.aliases
                where = "$(table.name).$a"
                if !isavailable(table, a)
                    @warn "wall2meld: $where is left out: it is not an alias of a signal (5.2.1)"
                    continue
                end
                stored = stored_transform(entry(table, a).t)
                try
                    stored isa Union{String,Nothing} || throw(InvalidTransformError(repr(stored)))
                    addalias!(t, a, something(aliasof(table, a)); transform = stored,
                        metadata = nonempty(variablemetadata(table, a)))
                catch e
                    e isa InvalidTransformError || rethrow()
                    @warn "wall2meld: $where is left out: $(sprint(showerror, e))"
                end
            end
            push!(writers, t)
        end
        objects = [addobject!(m, o.name; metadata = nonempty(o.metadata)) for o in wall.objects]
        finalize!(m)
        for (table, t) in zip(wall.tables, writers)
            # Read under the wall's lock one signal at a time; a wall being refreshed meanwhile
            # could give columns of different lengths, so they are cut to the shortest
            columns = [storedcolumn(table, s) for s in table.signals]
            n = isempty(columns) ? 0 : minimum(length, columns)
            for (s, c) in zip(table.signals, columns)
                writecolumn!(t, s, length(c) == n ? c : c[1:n])
            end
        end
        for (o, writer) in zip(wall.objects, objects)
            addfields!(writer, fields(o))
        end
    end
    return nothing
end

"""
    writerecon(dest, table; name = "data", kwargs...) -> dest
    writerecon(dest, name => table, ...; kwargs...) -> dest

Writes [Tables.jl](https://github.com/JuliaData/Tables.jl) tables (a `DataFrame`, a
`CSV.File`, an Arrow table, a named tuple of vectors, ...) as the tables of a recon file: each
column a signal, named by the column's name, its values written as
[`writecolumn!`](@ref) writes them (`missing` as nil). `dest` is a path or an `IO`.

Keyword arguments:

- `format`: `:meld` or `:wall`; by default a wall for a path ending in `.wll`, else a meld;
- `metadata`: the file's metadata (`fmeta`);
- `objects`: objects to write, as `name => fields` pairs (a dictionary or a vector of pairs);
- `compress`, `shuffle`: for a meld, as [`MeldWriter`](@ref) takes them;
- `flushbytes`: for a wall, as [`WallWriter`](@ref) takes it.

A table's metadata and its columns' metadata, for tables that have them through DataAPI.jl
(`DataFrames.metadata` and `colmetadata`), are written as the table's `tmeta` and its
variables' `vmeta`. Tables are written in the order given.
"""
function writerecon(dest, table; name::Union{AbstractString,Nothing} = nothing, kwargs...)
    # A Dyad analysis result (dyad.jl) is converted through its solution
    isdyadresult(table) && return writedyad(dest, table; name = something(name, "solution"), kwargs...)
    return writerecon(dest, String(something(name, "data")) => table; kwargs...)
end

function writerecon(dest, tables::Pair...; format::Union{Symbol,Nothing} = nothing,
    metadata = nothing, objects = (), compress::Symbol = :none,
    shuffle::Bool = compress !== :none, flushbytes::Integer = 65536)
    f = something(format, dest isa AbstractString && endswith(lowercase(dest), ".wll") ? :wall : :meld)
    f in (:meld, :wall) || throw(ArgumentError("format is :meld or :wall, not $(repr(f))"))
    for (_, t) in tables
        Tables.istable(t) || throw(ArgumentError("a $(typeof(t)) is not a Tables.jl table"))
    end
    if f === :wall
        compress === :none || throw(ArgumentError("walls are never compressed (7.3)"))
        WallWriter(w -> writetables!(w, tables, objects), dest; metadata, flushbytes)
    else
        MeldWriter(w -> writetables!(w, tables, objects), dest; metadata, compress, shuffle)
    end
    return dest
end

function writetables!(w::ReconWriter, tables, objects)
    declared = Tuple{TableWriter,Any}[]
    for (name, source) in tables
        t = addtable!(w, name; metadata = tablemetadata(source))
        if source isa ReconDataTable
            # Signals, then aliases stored with their signal's data
            for c in datacolumns(source)
                c.of === nothing && addsignal!(t, c.name; metadata = nonempty(c.metadata))
            end
            for c in datacolumns(source)
                c.of === nothing ||
                    addalias!(t, c.name, c.of; transform = c.transform, metadata = nonempty(c.metadata))
            end
            cols = NamedTuple{Tuple(Symbol(c.name) for c in datacolumns(source) if c.of === nothing)}(
                Tuple(c.values for c in datacolumns(source) if c.of === nothing))
        else
            cols = Tables.columns(source)
            for c in Tables.columnnames(cols)
                addsignal!(t, String(c); metadata = columnmetadata(source, c))
            end
        end
        push!(declared, (t, cols))
    end
    os = [(fields isa ReconDataObject ? addobject!(w, name; metadata = nonempty(fields.metadata)) :
           addobject!(w, name), fields isa ReconDataObject ? fields.fields : fields)
          for (name, fields) in objects]
    finalize!(w)
    for (t, cols) in declared
        if t isa MeldTableWriter
            for c in Tables.columnnames(cols)
                writecolumn!(t, String(c), Tables.getcolumn(cols, c))
            end
        else
            addrows!(t::WallTableWriter, cols)
        end
    end
    for (o, fields) in os
        addfields!(o, fields)
    end
    return nothing
end

# Metadata through DataAPI.jl, keys sorted (DataFrames keeps them in a Dict)
tablemetadata(x::ReconDataTable) = nonempty(getfield(x, :metadata))
function tablemetadata(x)
    DataAPI.metadatasupport(typeof(x)).read || return nothing
    keys = sort!(collect(String, DataAPI.metadatakeys(x)))
    return isempty(keys) ? nothing : ReconDict(k => DataAPI.metadata(x, k) for k in keys)
end

function columnmetadata(x, c::Symbol)
    DataAPI.colmetadatasupport(typeof(x)).read || return nothing
    keys = sort!(collect(String, DataAPI.colmetadatakeys(x, c)))
    return isempty(keys) ? nothing : ReconDict(k => DataAPI.colmetadata(x, c, k) for k in keys)
end
