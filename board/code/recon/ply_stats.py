#!/usr/bin/env python
"""读 COLMAP 融合出的 PLY，报点数、包围盒和在主轴方向上的尺寸比。"""
import sys
from pathlib import Path

import numpy as np


def read_ply_xyz(path):
    TYPE = {
        "char": "i1", "uchar": "u1", "short": "i2", "ushort": "u2",
        "int": "i4", "uint": "u4", "float": "f4", "double": "f8",
    }
    with open(path, "rb") as f:
        if f.readline().strip() != b"ply":
            raise SystemExit("不是 PLY")
        n = 0
        fields = []
        while True:
            line = f.readline().strip()
            if not line:
                continue
            parts = line.split()
            if parts[0] == b"element" and parts[1] == b"vertex":
                n = int(parts[2])
            elif parts[0] == b"property" and parts[1] != b"list":
                fields.append((parts[-1].decode(), "<" + TYPE[parts[1].decode()]))
            elif parts[0] == b"end_header":
                break
        dt = np.dtype(fields)
        buf = np.frombuffer(f.read(n * dt.itemsize), dtype=dt, count=n)
    props = [f[0] for f in fields]
    return np.stack([buf["x"], buf["y"], buf["z"]], axis=1).astype(np.float64), props


def main():
    for p in sys.argv[1:]:
        xyz, props = read_ply_xyz(p)
        c = xyz - xyz.mean(0)
        w, v = np.linalg.eigh(c.T @ c)
        order = np.argsort(w)[::-1]
        proj = c @ v[:, order]
        ext = proj.max(0) - proj.min(0)
        print(f"{Path(p).name}: {len(xyz):,} 点  属性={','.join(props)}")
        print(f"  包围盒 (任意单位): {xyz.max(0) - xyz.min(0)}")
        print(f"  主轴尺寸        : {ext.round(1)}")
        print(f"  尺寸比          : {(ext / ext[0]).round(3)}")


if __name__ == "__main__":
    main()
