# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# The default prefetch of a URLSource: 64 KiB
const DEFAULT_PREFETCH = 64 * 1024

"""
    URLSource(url; headers = Pair{String,String}[], timeout = 30, prefetch = 64 * 1024,
              downloader = nothing)

A source over an `http` or `https` URL, read with HTTP `Range` requests through the
`Downloads` standard library (CLARIFICATIONS 10).

- `headers` are sent with every request (for example `"Authorization" => "Bearer ..."`);
  `timeout` is in seconds; `downloader` is a `Downloads.Downloader` to use instead of the
  default one.
- The first read that starts within `prefetch` bytes of the start fetches at least that many
  from byte 0 and keeps them, so opening a meld usually costs one request for its header;
  `prefetch = 0` turns this off.
- A server that ignores `Range` and answers `200` with the whole file is handled: the whole
  body is kept and later reads need no requests.
- A `416` (range not satisfiable) is the end of the file. An answer shorter than asked for
  that does not reach the end of the file is completed with further requests.
- If the file's `ETag` (or, without one, `Last-Modified`) changes between requests, reads
  throw [`SourceChangedError`](@ref) rather than mix two versions of the file.
- Other statuses throw [`HttpError`](@ref); a failed connection is an `HttpError` with
  status 0.

[`sourcesize`](@ref) gives the size from a `Content-Range` once known, else asks with a `HEAD`
request (`nothing` if the server does not say).
"""
mutable struct URLSource <: ByteSource
    const url::String
    const headers::Vector{Pair{String,String}}
    const timeout::Float64
    const prefetch::Int64
    const downloader::Union{Nothing,Downloads.Downloader}
    const lock::ReentrantLock
    # The bytes from byte 0, as the first read near the start fetched them
    head::Union{Nothing,Vector{UInt8}}
    # The whole file, once a server has sent it (ignoring Range)
    whole::Union{Nothing,Vector{UInt8}}
    size::Union{Nothing,Int64}
    # The ETag or Last-Modified of the first response that had one
    validator::Union{Nothing,String}
    "The number of HTTP requests made, for tests and diagnostics."
    requests::Int
end

function URLSource(url::AbstractString; headers = Pair{String,String}[], timeout::Real = 30,
                   prefetch::Integer = DEFAULT_PREFETCH,
                   downloader::Union{Nothing,Downloads.Downloader} = nothing)
    isurl(url) || throw(ArgumentError("not an http or https URL: $url"))
    prefetch >= 0 || throw(ArgumentError("prefetch must be non-negative, not $prefetch"))
    hdrs = Pair{String,String}[String(first(h)) => String(last(h)) for h in headers]
    return URLSource(String(url), hdrs, Float64(timeout), Int64(prefetch), downloader,
        ReentrantLock(), nothing, nothing, nothing, nothing, 0)
end

Base.show(io::IO, src::URLSource) = print(io, "URLSource(", repr(src.url), ")")

function readbytes(src::URLSource, offset::Int64, n::Int64)
    n == 0 && return UInt8[]
    lock(src.lock) do
        stop = offset + n
        whole = src.whole
        whole === nothing || return slice(whole, offset, n)
        size = src.size
        size !== nothing && offset >= size && return UInt8[]
        head = src.head
        if head === nothing && src.prefetch > 0 && offset < src.prefetch
            head = fetchrange(src, Int64(0), max(src.prefetch, stop))
            whole = src.whole   # the prefetch may have found a server ignoring Range
            whole === nothing || return slice(whole, offset, n)
            src.head = head
        end
        if head !== nothing && (stop <= length(head) || src.size == length(head))
            return slice(head, offset, n)
        end
        return fetchrange(src, offset, stop)
    end
end

function sourcesize(src::URLSource)
    lock(src.lock) do
        src.size === nothing || return src.size
        if src.prefetch > 0
            read(src, 0, 1)
            src.size === nothing || return src.size
        end
        # No Content-Range seen: ask for the length. A compressed response's is not the file's.
        response, _ = request(src, "HEAD", nothing)
        if response.status == 200 && !hasheader(response, "content-encoding")
            len = header(response, "content-length")
            if len !== nothing
                value = tryparse(Int64, len)
                value === nothing || (src.size = value)
            end
        end
        return src.size
    end
end

# The bytes [from, to) of the file, or fewer only where it ends. Called with the lock held.
function fetchrange(src::URLSource, from::Int64, to::Int64)::Vector{UInt8}
    out = UInt8[]
    while from < to
        response, body = request(src, "GET", "bytes=$(from)-$(to - 1)")
        status = response.status
        if status == 416
            # The range starts at or past the end of the file
            total = contentrange(src, response, nothing)[3]
            total === nothing || (src.size = total)
            if total !== nothing && from < total
                throw(HttpError(416, src.url, "range $(from)-$(to - 1) refused, though the file has $total bytes"))
            end
            return out
        elseif status == 200
            # The server ignored Range and sent the whole file: keep it (CLARIFICATIONS 10)
            checkvalidator(src, response)
            src.whole = body
            src.size = length(body)
            append!(out, slice(body, from, to - from))
            return out
        elseif status == 206
            checkvalidator(src, response)
            start, _, total = contentrange(src, response, from)
            total === nothing || (src.size = total)
            start == from || throw_format(:range,
                "asked $(src.url) for bytes from $from, got bytes from $start")
            got = min(length(body), to - from)
            append!(out, view(body, 1:got))
            from += got
            # A short answer: the end of the file if it says so, or if it sent nothing
            got == 0 && return out
            total !== nothing && from >= total && return out
        else
            throw(HttpError(status, src.url, response.message))
        end
    end
    return out
end

function request(src::URLSource, method::String, range::Union{Nothing,String})
    headers = copy(src.headers)
    range === nothing || push!(headers, "Range" => range)
    output = IOBuffer()
    src.requests += 1
    response = Downloads.request(src.url; method, headers, timeout = src.timeout,
        output = method == "HEAD" ? nothing : output, throw = false, downloader = src.downloader)
    if response isa Downloads.RequestError
        throw(HttpError(0, src.url, response.message))
    end
    return response, take!(output)
end

function header(response::Downloads.Response, name::String)
    for (k, v) in response.headers
        k == name && return v   # Downloads gives the names in lowercase
    end
    return nothing
end

hasheader(response::Downloads.Response, name::String) = header(response, name) !== nothing

const CONTENT_RANGE = r"^bytes\s+(?:(\d+)-(\d+)|\*)/(\d+|\*)$"

# Content-Range's (start, end, total), each nothing where absent or "*". A 206 without one
# is taken to start where asked (expected); a malformed one is an error.
function contentrange(src::URLSource, response::Downloads.Response, expected::Union{Nothing,Int64})
    value = header(response, "content-range")
    value === nothing && return expected, nothing, nothing
    m = match(CONTENT_RANGE, strip(value))
    m === nothing && throw_format(:range, "$(src.url) answered with Content-Range $(repr(value))")
    parse_or_nothing(s) = s === nothing || s == "*" ? nothing : parse(Int64, s)
    return parse_or_nothing(m[1]), parse_or_nothing(m[2]), parse_or_nothing(m[3])
end

function checkvalidator(src::URLSource, response::Downloads.Response)
    validator = header(response, "etag")
    validator === nothing && (validator = header(response, "last-modified"))
    validator === nothing && return nothing
    if src.validator === nothing
        src.validator = validator
    elseif validator != src.validator
        throw(SourceChangedError(src.url, something(src.validator), validator))
    end
    return nothing
end
