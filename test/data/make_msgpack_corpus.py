# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT
"""Writes msgpack_corpus.msgpack, the decoder's cross-check against Python msgpack.

Random msgpack values are written byte by byte in every format, canonical or not (small
integers in int 64, short strings in str 32, float 32, invalid UTF-8, maps with repeated keys,
nesting), then decoded by Python msgpack as pyrecon does (raw=False, strict_map_key=False,
unicode_errors="replace") and packed again canonically (floats as float 64). Truncated and
corrupted copies are added too; those Python refuses are expected to be refused.

The corpus is one msgpack array of [input (bin), expected (bin, or nil for "refused")].
The Julia tests decode each input, widen Float32 to Float64, encode it and compare.

    python make_msgpack_corpus.py   (needs the msgpack package; output beside this file)
"""
import os
import random
import struct

import msgpack

rng = random.Random(20261219)


def header(small_base, small_max, fmts, n):
    """A container or string header: the fix form when it fits (sometimes), else a wider one."""
    options = [f for f in fmts if n < (1 << (8 * f[1]))]
    if n <= small_max and (not options or rng.random() < 0.6):
        return bytes([small_base | n])
    code, width = rng.choice(options)
    return bytes([code]) + n.to_bytes(width, "big")


def gen_int():
    kind = rng.randrange(6)
    if kind == 0:
        v = rng.randrange(-32, 128)
    elif kind == 1:
        v = rng.choice([127, 128, 255, 256, 65535, 65536, 2**32 - 1, 2**32, 2**63 - 1, 2**63, 2**64 - 1,
                        -32, -33, -128, -129, -32768, -32769, -2**31, -2**31 - 1, -2**63])
    elif kind == 2:
        v = rng.randrange(-2**63, 2**63)
    else:
        v = rng.randrange(-70000, 70000)
    # Any format that holds it, not only the smallest
    fmts = []
    if 0 <= v < 128:
        fmts.append(bytes([v]))
    if -32 <= v < 0:
        fmts.append(struct.pack(">b", v))
    for code, fmt, lo, hi in [(0xcc, ">B", 0, 255), (0xcd, ">H", 0, 65535), (0xce, ">I", 0, 2**32 - 1),
                              (0xcf, ">Q", 0, 2**64 - 1), (0xd0, ">b", -128, 127), (0xd1, ">h", -32768, 32767),
                              (0xd2, ">i", -2**31, 2**31 - 1), (0xd3, ">q", -2**63, 2**63 - 1)]:
        if lo <= v <= hi:
            fmts.append(bytes([code]) + struct.pack(fmt, v))
    return rng.choice(fmts)


def gen_float():
    v = rng.choice([0.0, -0.0, 1.5, -2.25, float("inf"), float("-inf"), float("nan"), 1e300, 5e-324,
                    rng.uniform(-1e6, 1e6), rng.random()])
    if rng.random() < 0.4 and not (abs(v) > 3e38 and v != float("inf") and v != float("-inf")):
        return b"\xca" + struct.pack(">f", v)
    return b"\xcb" + struct.pack(">d", v)


def gen_text_bytes():
    kind = rng.randrange(5)
    if kind == 0:
        s = "".join(rng.choice("abcxyz_.[]0") for _ in range(rng.randrange(0, 40))).encode()
    elif kind == 1:
        s = "".join(chr(rng.choice([0xe9, 0x3b1, 0x4e2d, 0x1f600, 0x41, 0xfffd]))
                    for _ in range(rng.randrange(0, 12))).encode()
    elif kind == 2:
        # Ill-formed UTF-8: lone continuation bytes, truncated sequences, surrogates, overlongs
        parts = [b"a", b"\x80", b"\xc3", b"\xe2\x82", b"\xed\xa0\x80", b"\xc0\xaf", b"\xf4\x90\x80\x80",
                 b"\xf0\x9f\x98", b"\xff", b"\xe9", "é".encode(), b"\xf8\x88\x80\x80\x80"]
        s = b"".join(rng.choice(parts) for _ in range(rng.randrange(1, 8)))
    elif kind == 3:
        s = bytes(rng.randrange(256) for _ in range(rng.randrange(0, 20)))
    else:
        s = b"x" * rng.choice([31, 32, 255, 256, 300])
    return s


def gen_str():
    s = gen_text_bytes()
    return header(0xa0, 31, [(0xd9, 1), (0xda, 2), (0xdb, 4)], len(s)) + s


def gen_bin():
    s = bytes(rng.randrange(256) for _ in range(rng.randrange(0, 20)))
    code, width = rng.choice([(0xc4, 1), (0xc5, 2), (0xc6, 4)])
    return bytes([code]) + len(s).to_bytes(width, "big") + s


def gen_scalar():
    return rng.choice([gen_int, gen_int, gen_float, gen_str, gen_bin,
                       lambda: rng.choice([b"\xc0", b"\xc2", b"\xc3"])])()


def gen_key():
    # Hashable in Python: no arrays or maps as keys
    return rng.choice([gen_str, gen_str, gen_str, gen_int, lambda: rng.choice([b"\xc0", b"\xc2", b"\xc3"])])()


def gen(depth=0):
    r = rng.random()
    if depth < 3 and r < 0.2:
        n = rng.randrange(0, 20 if depth == 0 else 6)
        return header(0x90, 15, [(0xdc, 2), (0xdd, 4)], n) + b"".join(gen(depth + 1) for _ in range(n))
    if depth < 3 and r < 0.35:
        n = rng.randrange(0, 20 if depth == 0 else 6)
        keys = [gen_key() for _ in range(n)]
        if n > 1 and rng.random() < 0.5:
            keys[rng.randrange(n)] = keys[rng.randrange(n)]  # a repeated key
        return header(0x80, 15, [(0xde, 2), (0xdf, 4)], n) + b"".join(k + gen(depth + 1) for k in keys)
    return gen_scalar()


def unpack(data):
    return msgpack.unpackb(data, raw=False, strict_map_key=False, unicode_errors="replace")


class Skip(Exception):
    pass


def expected(data):
    try:
        value = unpack(data)
    except TypeError as e:
        # A corrupted copy whose map key became an array or map: Python cannot hold it in a
        # dict (unhashable), recon readers in other languages can. Not a case for the corpus.
        raise Skip() from e
    except Exception:
        return None
    if contains_ext(value):
        # ext values are refused by recon readers but decoded by Python
        raise Skip()
    return msgpack.packb(value, use_bin_type=True)


def contains_ext(value):
    if isinstance(value, msgpack.ExtType):
        return True
    if isinstance(value, list):
        return any(contains_ext(v) for v in value)
    if isinstance(value, dict):
        return any(contains_ext(k) or contains_ext(v) for k, v in value.items())
    return False


cases = []


def add(data, expect=...):
    try:
        cases.append([data, expected(data) if expect is ... else expect])
    except Skip:
        pass


for i in range(500):
    data = gen()
    add(data)
    if len(data) > 1 and i % 3 == 0:
        add(data[: rng.randrange(0, len(data))])
    if len(data) > 1 and i % 5 == 0:
        bad = bytearray(data)
        bad[rng.randrange(len(bad))] = rng.choice([0xc1, 0xdd, 0xdf, 0xdb, 0xff, 0x00])
        add(bytes(bad))
    if i % 7 == 0:
        add(data + b"\x01", None)  # bytes after the value

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "msgpack_corpus.msgpack")
with open(out, "wb") as f:
    f.write(msgpack.packb(cases, use_bin_type=True))
print(len(cases), "cases,", sum(c[1] is None for c in cases), "refused")
