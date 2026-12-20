# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# The writer of recon-spec's read/write matrix (matrix/README.md): bin/recon-write.jl

# A scenario's value of type ty as written: float32 signals are stored as float 32
scenariovalue(x, ty) = ty == "float32" ? Float32(x) : x

scenariolist(d, k) = (x = get(d, k, nothing); x isa Vector{Any} ? x : Any[])
scenariomap(d, k) = (x = get(d, k, nothing); x isa ReconDict && !isempty(x) ? x : nothing)

# Writes a scenario (decoded from msgpack) as a wall or a meld
function write_scenario(s::ReconDict, path::AbstractString; format::Symbol)
    tables = scenariolist(s, "tables")
    objects = scenariolist(s, "objects")
    declare = function (w)
        ts = TableWriter[]
        for t in tables
            tw = addtable!(w, t["name"]; metadata = scenariomap(t, "metadata"))
            for v in scenariolist(t, "signals")
                addsignal!(tw, v["name"]; metadata = scenariomap(v, "metadata"))
            end
            for a in scenariolist(t, "aliases")
                addalias!(tw, a["name"], a["of"]; transform = get(a, "transform", nothing),
                    metadata = scenariomap(a, "metadata"))
            end
            push!(ts, tw)
        end
        os = [addobject!(w, o["name"]; metadata = scenariomap(o, "metadata")) for o in objects]
        finalize!(w)
        return ts, os
    end
    types(t) = String[v["type"] for v in scenariolist(t, "signals")]
    if format === :wall
        WallWriter(path; metadata = scenariomap(s, "metadata")) do w
            ts, os = declare(w)
            for (t, tw) in zip(tables, ts)
                ty = types(t)
                for row in scenariolist(t, "rows")
                    addrow!(tw::WallTableWriter, Any[scenariovalue(x, y) for (x, y) in zip(row, ty)])
                end
            end
            for (o, ow) in zip(objects, os), f in scenariolist(o, "fields")
                addfields!(ow, f)
            end
        end
    else
        MeldWriter(path; metadata = scenariomap(s, "metadata")) do w
            ts, os = declare(w)
            for (t, tw) in zip(tables, ts)
                rows = scenariolist(t, "rows")
                for (k, (v, ty)) in enumerate(zip(scenariolist(t, "signals"), types(t)))
                    column = Any[scenariovalue(row[k], ty) for row in rows]
                    writecolumn!(tw::MeldTableWriter, v["name"], column)
                end
            end
            for (o, ow) in zip(objects, os), f in scenariolist(o, "fields")
                addfields!(ow, f)
            end
        end
    end
    return nothing
end

# The recon-write command (bin/recon-write.jl): SCENARIO.msgpack OUT, a wall if OUT ends in
# .wll, else a meld. Returns the exit status: 0 written, 1 failed, 2 for wrong arguments (3,
# "cannot write this scenario", is never needed: every scenario can be written).
function write_main(args::Vector{String}; err::IO = stderr)::Int
    if length(args) != 2 || any(a -> startswith(a, "-"), args)
        println(err, "usage: recon-write SCENARIO.msgpack OUT\n" *
                     "Writes a read/write matrix scenario (recon-spec matrix/README.md): a wall if OUT ends in .wll, else a meld.")
        return 2
    end
    try
        s = MsgPack.decode(read(args[1]))
        s isa ReconDict || throw(ArgumentError("the scenario is not a msgpack map"))
        write_scenario(s, args[2]; format = endswith(args[2], ".wll") ? :wall : :meld)
        return 0
    catch e
        e isa InterruptException && rethrow()
        println(err, "recon-write: ", sprint(showerror, e))
        return 1
    end
end
