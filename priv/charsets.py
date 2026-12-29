"""Writes charsets.bin, the tables that Undoc.Charset embeds, from Python's codecs.

First the upper half (128..255) of each single-byte charset, then a grid of lead
bytes 0x81..0xFE by trail bytes 0x40..0xFE for each double-byte one. An entry is
a UTF-16 code unit, big endian, and 0 is a code that isn't used.
"""
import os

SINGLE = """cp1250 cp1251 cp1252 cp1253 cp1254 cp1255 cp1256 cp1257 cp1258 cp874
iso8859_2 iso8859_3 iso8859_4 iso8859_5 iso8859_6 iso8859_7 iso8859_8 iso8859_10
iso8859_13 iso8859_14 iso8859_15 iso8859_16 koi8_r koi8_u mac_roman cp437 cp850
cp852 cp866""".split()
DOUBLE = "cp932 gbk cp950 cp949".split()


def unit(code, codec):
    try:
        text = code.decode(codec)
    except UnicodeDecodeError:
        return b"\0\0"
    return text.encode("utf-16-be") if len(text) == 1 and ord(text) < 0x10000 else b"\0\0"


with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "charsets.bin"), "wb") as out:
    for codec in SINGLE:
        out.write(b"".join(unit(bytes([b]), codec) for b in range(128, 256)))
    for codec in DOUBLE:
        for lead in range(0x81, 0xFF):
            out.write(b"".join(unit(bytes([lead, t]), codec) for t in range(0x40, 0xFF)))
