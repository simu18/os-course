#!/usr/bin/env python3

import statistics
import struct
import sys

PAGE = 4096
HEADER = "<8sIQIIQI"          # magic, version, node_count, record_size, fan_out, root, flags (40 bytes)


def stats(fn):
    d = open(fn, "rb").read()
    magic, ver, n, rs, fan, root, flags = struct.unpack_from(HEADER, d, 0)
    assert magic == b"GCACHEG1" and fan == 1, "not a chain graph file"
    cur, hops = root, 0
    same = adj = near = far = 0
    jumps = []
    while True:
        off = 40 + cur * rs
        value, degree, _, child = struct.unpack_from("<qIIQ", d, off)   # 8 + 4 + 4 + 8 = 24 bytes
        if degree == 0:
            break
        dp = abs((40 + child * rs) // PAGE - off // PAGE)
        jumps.append(dp)
        if dp == 0:
            same += 1
        elif dp == 1:
            adj += 1
        elif dp <= 64:
            near += 1
        else:
            far += 1
        cur, hops = child, hops + 1
    print(f"{fn}: nodes={n} hops={hops}\n"
          f"  same page {same / hops:6.1%} | next page {adj / hops:6.1%} | "
          f"2..64 pages {near / hops:6.1%} | >64 pages {far / hops:6.1%} | "
          f"median hop {statistics.median(jumps):.0f} pages")


for f in sys.argv[1:]:
    stats(f)
