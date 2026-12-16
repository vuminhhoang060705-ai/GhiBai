"""Xuất bpe.vocab từ bpe.model (protobuf của SentencePiece), không cần cài thêm gì."""
import struct, sys

def varint(b, i):
    n = s = 0
    while True:
        c = b[i]; i += 1
        n |= (c & 127) << s; s += 7
        if c < 128: return n, i

def fields(b):
    i = 0
    while i < len(b):
        k, i = varint(b, i)
        t = k & 7
        if t == 0: v, i = varint(b, i)
        elif t == 1: v, i = b[i:i + 8], i + 8
        elif t == 2:
            n, i = varint(b, i)
            v, i = b[i:i + n], i + n
        else: v, i = b[i:i + 4], i + 4
        yield k >> 3, v

with open(sys.argv[2], "w", encoding="utf-8") as out:
    for n, v in fields(open(sys.argv[1], "rb").read()):
        if n != 1: continue
        p, score = "", 0.0
        for m, x in fields(v):
            if m == 1: p = x.decode("utf-8")
            if m == 2: score = struct.unpack("<f", x)[0]
        out.write(f"{p}\t{score}\n")
