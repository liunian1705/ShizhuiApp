#!/usr/bin/env python
"""读 COLMAP 的相机与位姿（TXT 格式），供 5.3 尺度等步骤使用。"""
import subprocess
import sys
from pathlib import Path

import numpy as np


def ensure_txt(model_dir: Path, colmap_exe: str | None = None) -> Path:
    """COLMAP 默认写二进制；需要 TXT 时自动转一份到 <model>_txt。"""
    model_dir = Path(model_dir)
    if (model_dir / "images.txt").is_file():
        return model_dir
    out = model_dir.parent / (model_dir.name + "_txt")
    if (out / "images.txt").is_file():
        return out
    out.mkdir(parents=True, exist_ok=True)
    exe = colmap_exe or "colmap"
    cmd = [exe, "model_converter", "--input_path", str(model_dir),
           "--output_path", str(out), "--output_type", "TXT"]
    rc = subprocess.call(cmd)
    if rc != 0:
        sys.exit(f"model_converter 失败，先用 `colmap model_converter` 手动转一次：{model_dir}")
    return out


def quat_to_R(qw, qx, qy, qz):
    return np.array([
        [1 - 2 * (qy * qy + qz * qz), 2 * (qx * qy - qz * qw), 2 * (qx * qz + qy * qw)],
        [2 * (qx * qy + qz * qw), 1 - 2 * (qx * qx + qz * qz), 2 * (qy * qz - qx * qw)],
        [2 * (qx * qz - qy * qw), 2 * (qy * qz + qx * qw), 1 - 2 * (qx * qx + qy * qy)],
    ])


def read_cameras(path: Path):
    """{camera_id: (model, fx, fy, cx, cy)}"""
    out = {}
    for line in Path(path).read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        p = line.split()
        out[int(p[0])] = (p[1], np.array([float(x) for x in p[4:8]]))
    return out


def read_images(path: Path):
    """[{name, cam, R, t}]，R,t 是 world→camera（与 5.3 代码的 [K R | K t] 一致）"""
    lines = [l for l in Path(path).read_text().splitlines() if l and not l.startswith("#")]
    out = []
    for i in range(0, len(lines), 2):
        p = lines[i].split()
        out.append({"id": int(p[0]), "name": p[9], "cam": int(p[8]),
                    "R": quat_to_R(*[float(x) for x in p[1:5]]),
                    "t": np.array([float(x) for x in p[5:8]])})
    return sorted(out, key=lambda d: d["name"])
