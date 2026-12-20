# [SciML, ModelingToolkit and Dyad](@id sciml)

```@meta
CurrentModule = ReconFormat
```

Solutions of the SciML solvers (DifferentialEquations.jl, OrdinaryDiffEq.jl, ModelingToolkit)
are written as recon files in one call, and recon tables are read back as time series
(`DiffEqArray`) or interpolants that drive models with recorded data.

```julia
using ModelingToolkit, OrdinaryDiffEqTsit5, ReconFormat

sol = solve(prob, Tsit5())
writerecon("rc.mld", sol; compress = :gzip)          # or "rc.wll" for a wall
writerecon("rc.mld", sol; saveat = 0:0.01:1)         # dense output at chosen times
df = DataFrame(recontable(sol))                      # in memory, metadata kept

A = todiffeqarray("rc.mld")                          # A[Symbol("capacitor.v")], A.t
f = interpolant("rc.mld", "capacitor.v")             # f(0.25)
```

This is done by package extensions, so ReconFormat itself depends on none of these packages:

| Extension | Loaded with | Adds |
|---|---|---|
| `ReconFormatSciMLExt` | SciMLBase, SymbolicIndexingInterface, RecursiveArrayTools | solutions to recon ([`recondata`](@ref), [`recontable`](@ref), `writerecon(dest, sol)`), and back ([`todiffeqarray`](@ref)) |
| `ReconFormatMTKExt` | ModelingToolkitBase, SymbolicIndexingInterface | ModelingToolkit's units, descriptions, bounds, inputs and outputs, and aliases |
| `ReconFormatDataInterpolationsExt` | DataInterpolations | [`interpolant`](@ref), [`interpolants`](@ref) |

OrdinaryDiffEq and ModelingToolkit load the first two; ModelingToolkit 11 is built on
ModelingToolkitBase, which triggers the second. Calling one of these functions without its
extension says what to load.

## What is written

`writerecon(dest, sol; kwargs...)` writes what [`recondata`](@ref)`(sol; kwargs...)` returns
(keyword arguments `format`, `compress`, `shuffle` and `flushbytes` go to the writer, as for
any table; `metadata` is added to the file's):

- **The table** `name` (default `"solution"`): a column `time` first, then the unknowns
  (states), then the observed variables (`observed = false` leaves those out). Values are those
  saved by the solver, at `sol.t`, or with `saveat = times` the solution's interpolation at
  those times (dense output, observed variables included).
- **Names** are the symbolic names with ModelingToolkit's `₊` separators written as `.`, without
  `(t)`: `capacitor₊v(t)` is `capacitor.v`. `strip_prefix = "model"` removes a leading
  `model.` from every name; `strip_prefix = :common` removes the components that every
  variable and parameter is in (none when one is at the top level). A solution without symbolic names (a plain `ODEProblem`) has columns
  `u[1]`, `u[2]`, ... (`u` for a scalar state). Array variables are written as a column per
  element, `x[1]`, `x[2,1]`.
- **Variable metadata** (`vmeta`): `kind` (`"unknown"`, `"observed"`, or `"discrete"` for a
  parameter time series), `component` (the dotted path of the component, `"capacitor"`, when
  there is one), `symbol` (the name as ModelingToolkit has it), and from ModelingToolkit's
  metadata: `units` (when the variable has one), `desc` (its description), `min`/`max` (finite
  bounds) and `causality` (`"input"` or `"output"`). Time has `desc` `"Time"` and the units of
  the independent variable (`"s"` for ModelingToolkit's `t` with DynamicQuantities loaded).
- **Units** (`units = Dict("capacitor.v" => "V")` gives or replaces them, by the names as
  written) are written in Modelica's syntax: `m/s`, `kg.m2`, `W/(m2.K)`. ModelingToolkit
  takes DynamicQuantities' SI units (`u"V"`), which keep only base dimensions, so a volt is
  written `m2.kg/(s3.A)` and an ohm `m2.kg/(s3.A2)`; a unit given as a string is written as it
  is. A unit with a scale (`u"km/h"` is `0.2777... m s⁻¹`) is written as it prints.
- **Aliases**: an observed variable whose equation is an unknown times a constant plus a
  constant (`vout ~ capacitor.v`, `neg ~ -capacitor.v`, `y ~ 2x + 1`) is written as an alias of
  that unknown, stored once (transform none, `inv`, or `aff(2.0,1.0)`). The equations are read
  from `observed(sys)` after `mtkcompile`; any other observed variable is evaluated and written
  as a column.
- **Parameters** as an object `"parameters"`: numbers, strings and vectors of numbers by name;
  other values (functions, structs, matrices) are left out, as are ModelingToolkit's
  `Initial(x)` parameters. Their units and descriptions are in the object's metadata (`ometa`):
  `{"units": {"resistor.R": "Ω"}, "desc": {...}}`. `parameters = false` leaves the object out.
- **Parameter time series** (ModelingToolkit's `@discretes`, changed by callbacks): a table
  per time series, `"solution_discretes_1"`, ..., each with its own `time` column.
- **File metadata** (`fmeta`): `generator` (`"ReconFormat.jl"`), `generator_version`, `system`
  (the system's name), `problem` (`"ODEProblem"`), `alg` (`"Tsit5"`), `retcode`
  (`"Success"`) and `stats` (the solver's counters).
- **Saved subsets**: a solution solved with `save_idxs` has only the saved states written; its
  observed variables are left out (they may depend on states that were not saved).
- **Ensembles**: an `EnsembleSolution` is written as a table and a parameters object per
  trajectory: `"solution_1"`, `"parameters_1"`, ...
- **Events**: a solution saved at an event has the time twice (the values before and after).
  The file keeps both rows, as recon allows, and so does [`todiffeqarray`](@ref);
  [`interpolant`](@ref) keeps one of them (by default the later).

## Dyad

Results of Dyad (JuliaHub) analyses (a `TransientAnalysis`'s
`TransientAnalysisSolution`, ...) are written in the same call:

```julia
result = MyTransient()                                # a Dyad analysis
writerecon("transient.mld", result; units = Dict("tank.level" => "m"))
df = DataFrame(recontable(result))
```

Dyad is not in Julia's General registry, so ReconFormat does not depend on it: a result is
recognised when DyadInterface is loaded (by its UUID) and the result's type is one of its types
that DyadInterface's `rebuild_sol` takes. `rebuild_sol` gives the ModelingToolkit solution,
which is written as above, with these differences:

- `strip_prefix = "model"` by default: an analysis' system holds the model as a subsystem
  named `model`, so `model.tank.level` is written `tank.level` (`strip_prefix = nothing` keeps
  it).
- The file's metadata has `"dyad"`: `analysis` (the result's type), `spec` (the analysis spec's
  type) and the spec's number, string and symbol fields (`stop`, `alg`, `abstol`, ...).
- Dyad keeps units in its own model files, not in the ModelingToolkit variables, so give them
  with `units`.

Without DyadInterface loaded, or for a type `rebuild_sol` does not take, convert the solution
itself: `writerecon(dest, DyadInterface.rebuild_sol(result); strip_prefix = "model")`.

## Reading back

[`todiffeqarray`](@ref) gives a RecursiveArrayTools `DiffEqArray` indexed by the column names
(`A[Symbol("capacitor.v")]`), with the numeric fields of the `"parameters"` object as named
parameters (`getp(A, :V)(A)`). [`interpolant`](@ref) and [`interpolants`](@ref) give
DataInterpolations.jl interpolants, which ModelingToolkit models can use as inputs (for
example through ModelingToolkitStandardLibrary's `ParametrizedInterpolation`, or registered as
a function of `t`).

## Functions and types

```@docs
recondata
recontable
writerecon(::Any, ::ReconData)
ReconData
ReconDataTable
ReconDataObject
todiffeqarray
interpolant
interpolants
```
