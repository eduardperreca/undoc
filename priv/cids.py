"""Writes cids.bin, the tables that Undoc.Pdf.Cid embeds, from Adobe's CMaps.

    python3 cids.py DIRECTORY

The directory has Adobe-{Japan1,GB1,CNS1,Korea1}-UCS2, from the pdf2unicode folder
of https://github.com/adobe-type-tools/mapping-resources-pdf (BSD license, in
LICENSE-Adobe.txt). Each table is its number of entries in 16 bits, and the UTF-16
code unit of each character number, big endian. 0 is one that has none: the few
that need more than a unit are left out.
"""
import os
import re
import sys

with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "cids.bin"), "wb") as out:
    for ordering in "Japan1 GB1 CNS1 Korea1".split():
        with open(os.path.join(sys.argv[1], f"Adobe-{ordering}-UCS2")) as file:
            cmap = file.read()
        units = {}
        for block in re.findall(r"beginbfchar(.*?)endbfchar", cmap, re.S):
            for cid, text in re.findall(r"<(\w+)>\s*<(\w+)>", block):
                units[int(cid, 16)] = int(text, 16) if len(text) == 4 else 0
        for block in re.findall(r"beginbfrange(.*?)endbfrange", cmap, re.S):
            assert "[" not in block
            for first, last, text in re.findall(r"<(\w+)>\s*<(\w+)>\s*<(\w+)>", block):
                for cid in range(int(first, 16), int(last, 16) + 1):
                    units[cid] = int(text, 16) + cid - int(first, 16) if len(text) == 4 else 0
        size = max(units) + 1
        out.write(size.to_bytes(2, "big"))
        out.write(b"".join((0 if u == 0xFFFD else u).to_bytes(2, "big") for u in map(lambda c: units.get(c, 0), range(size))))
