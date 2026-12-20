# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

"""
    ReconError <: Exception

The supertype of every error this package throws about data or sources. Wrong arguments
(a negative offset, a value `MsgPack.encode` cannot write) throw Base's `ArgumentError`
instead.

Subtypes: [`ReconFormatError`](@ref), [`InvalidTransformError`](@ref), [`HttpError`](@ref),
[`SourceChangedError`](@ref).
"""
abstract type ReconError <: Exception end

"""
    ReconFormatError(kind::Symbol, msg::String)

The data is not valid msgpack or recon: corrupt, truncated, or of another format. `kind` says
what, for programs and tests to check rather than the message:

- `:truncated`: the data ends inside a value, a container declares more elements than there
  are bytes left (refused before anything is allocated), or a source ends before the bytes
  [`readexactly`](@ref) needs;
- `:ext`: a msgpack `ext` value, which recon does not use (CLARIFICATIONS 2.3.2);
- `:invalid`: the byte `0xc1`, which msgpack never uses;
- `:trailing`: bytes follow the one value `MsgPack.decode` expects;
- `:type`: a value of another type than expected (e.g. `MsgPack.unpack_column` on a
  value that is not an array);
- `:range`: a server answered a `Range` request with other bytes than were asked for.
"""
struct ReconFormatError <: ReconError
    kind::Symbol
    msg::String
end

Base.showerror(io::IO, e::ReconFormatError) = print(io, "ReconFormatError (", e.kind, "): ", e.msg)

"""
    InvalidTransformError(text::String)

A transform string that does not follow the grammar of CLARIFICATIONS 8.1. A reader should
report it and return the base values untransformed, or refuse that one variable (8.3).
`text` is the string as found.
"""
struct InvalidTransformError <: ReconError
    text::String
end

function Base.showerror(io::IO, e::InvalidTransformError)
    print(io, "InvalidTransformError: invalid transform ")
    show(io, e.text)
    print(io, ": expected \"inv\" or \"aff(scale,offset)\"")
end

"""
    HttpError(status::Int, url::String, msg::String)

An HTTP request failed: `status` is the response's status code, or 0 when there was no
response (a network error, a timeout; `msg` then says what happened).
"""
struct HttpError <: ReconError
    status::Int
    url::String
    msg::String
end

function Base.showerror(io::IO, e::HttpError)
    print(io, "HttpError: ")
    if e.status == 0
        print(io, "requesting ", e.url, " failed: ", e.msg)
    else
        print(io, "HTTP ", e.status, " reading ", e.url)
        isempty(e.msg) || print(io, ": ", e.msg)
    end
end

"""
    SourceChangedError(url::String, before::String, after::String)

A remote file changed between two requests: its `ETag` (or, without one, `Last-Modified`)
was `before` and is now `after`, so bytes already read may not belong with bytes read now.
"""
struct SourceChangedError <: ReconError
    url::String
    before::String
    after::String
end

function Base.showerror(io::IO, e::SourceChangedError)
    print(io, "SourceChangedError: ", e.url, " changed while being read (was ", e.before,
        ", now ", e.after, ")")
end

@noinline throw_format(kind::Symbol, msg::String) = throw(ReconFormatError(kind, msg))
