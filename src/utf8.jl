# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Strings from msgpack `str` values (CLARIFICATIONS 2.1.4: a reader should not fail on legacy
# strings that are not UTF-8). Julia's String can hold any bytes, but recon readers agree on
# Python's "replace" decoding: each maximal subpart of an ill-formed sequence (Unicode 3.9,
# table 3-7) becomes one U+FFFD. The siblings do the same (TextDecoder in tsrecon, utf8_decode
# in mrecon), so a name or a value reads the same everywhere.

const REPLACEMENT = codeunits("\ufffd")

# The byte vectors the decoder reads without copying: anything else is copied into a Vector
const Bytes = Union{Vector{UInt8},SubArray{UInt8,1,Vector{UInt8},Tuple{UnitRange{Int}},true}}

# The n bytes from index `from` of b as a valid UTF-8 String, each maximal ill-formed subpart
# replaced by U+FFFD
function utf8_string(b::Bytes, from::Int, n::Int)::String
    s = String(b[from:from+n-1])
    isvalid(s) && return s
    return repair_utf8(codeunits(s))
end

function repair_utf8(b::AbstractVector{UInt8})::String
    out = IOBuffer(; sizehint = length(b) + 16)
    i = firstindex(b)
    n = lastindex(b)
    @inbounds while i <= n
        c = b[i]
        if c < 0x80
            write(out, c)
            i += 1
            continue
        end
        # The sequence's length and the range allowed for its second byte (table 3-7)
        lo, hi = 0x80, 0xbf
        if 0xc2 <= c <= 0xdf
            len = 2
        elseif c == 0xe0
            len, lo = 3, 0xa0
        elseif 0xe1 <= c <= 0xec || c == 0xee || c == 0xef
            len = 3
        elseif c == 0xed
            len, hi = 3, 0x9f
        elseif c == 0xf0
            len, lo = 4, 0x90
        elseif 0xf1 <= c <= 0xf3
            len = 4
        elseif c == 0xf4
            len, hi = 4, 0x8f
        else
            # 0x80-0xc1 and 0xf5-0xff never start a sequence
            write(out, REPLACEMENT)
            i += 1
            continue
        end
        j = i + 1
        complete = true
        for k in 1:len-1
            if j > n
                complete = false
                break
            end
            d = b[j]
            if k == 1 ? !(lo <= d <= hi) : !(0x80 <= d <= 0xbf)
                complete = false
                break
            end
            j += 1
        end
        # Incomplete: bytes i:j-1 are the maximal subpart; byte j starts afresh
        complete ? write(out, view(b, i:j-1)) : write(out, REPLACEMENT)
        i = j
    end
    return String(take!(out))
end
