# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

"""
    ReconError <: Exception

The supertype of every error this package throws about data or sources. Wrong arguments
(a negative offset, a value `MsgPack.encode` cannot write) throw Base's `ArgumentError`
instead.

Subtypes: [`ReconFormatError`](@ref), [`InvalidTransformError`](@ref), [`HttpError`](@ref),
[`SourceChangedError`](@ref), [`MissingDataError`](@ref), [`UnsupportedCodecError`](@ref),
[`UnsupportedFilterError`](@ref).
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
- `:range`: a server answered a `Range` request with other bytes than were asked for;
- `:identifier`: the file does not start with the identifier expected (`recon:meld:v01`,
  `recon:wall:v01`): another format, or another version (CLARIFICATIONS 1.1.4);
- `:header`: the header is not a msgpack map;
- `:block`: a meld block overlaps the header (1.3.3);
- `:codec`: a compressed block is damaged, is not of the file's codec, or decompresses to
  more than a block of its size can (7.1);
- `:column`: a column block is not one msgpack array (5.3.4), a shuffled block is not a
  column of floats of one width (7.7), or a table's columns differ in length;
- `:object`: an object's block is not a map (5.4).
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

"""
    MissingDataError(msg::String)

A variable's or object's data cannot be read because the header does not locate it: its `i`
or `l` is not an unsigned integer (one below 2^63), as when the writer was interrupted
(CLARIFICATIONS 6.4); or a wall alias names no signal of its table (5.2.1). The rest of the
file reads as usual.
"""
struct MissingDataError <: ReconError
    msg::String
end

Base.showerror(io::IO, e::MissingDataError) = print(io, "MissingDataError: ", e.msg)

"""
    UnsupportedCodecError(codec)

A meld's data blocks are stored with a codec this reader cannot decompress: `codec` is the
header's `comp` as found (another string, a number, ...). The header (names, metadata) still
reads; the data is refused rather than read as if uncompressed (CLARIFICATIONS 7.4, 7.5).
"""
struct UnsupportedCodecError <: ReconError
    codec::Any
end

function Base.showerror(io::IO, e::UnsupportedCodecError)
    print(io, "UnsupportedCodecError: the data is compressed with the codec ")
    show(io, e.codec)
    print(io, ", which this reader cannot decompress (CLARIFICATIONS 7.5)")
end

"""
    UnsupportedFilterError(filter, variable::String)

A meld variable's block has a filter (`f`) this reader does not know, or has one in a file
whose `comp` is not a string: that variable is unreadable (CLARIFICATIONS 7.7). `filter` is
`f` as found; `variable` is `table.variable`.
"""
struct UnsupportedFilterError <: ReconError
    filter::Any
    variable::String
end

function Base.showerror(io::IO, e::UnsupportedFilterError)
    print(io, "UnsupportedFilterError: ", e.variable, " has the filter ")
    show(io, e.filter)
    print(io, ", which this reader cannot read (CLARIFICATIONS 7.7)")
end

@noinline throw_format(kind::Symbol, msg::String) = throw(ReconFormatError(kind, msg))
