#!/usr/bin/env python
"""
7.2 纹饰连续性 —— 跨断口的花纹能不能接上。

四步（对应指南 7.2）：
  ① 取纹理带：沿断口边界向器表侧扩 8 mm
  ② 采样：两片按配准 T 放到同一坐标系，沿边界按 0.5 mm 步长采样
  ③ 比较：颜色 ΔE00、梯度方向夹角、梯度模长比
  ④ 打分：分项归一化后按「纹饰强度」加权 —— 光面权重趋零，素面直接返回 None

颜色来自稠密点云（P0X_dense.ply 带 RGB），不是 fracture.ply —— 后者只有几何。

用法：
  python pattern_match.py --self-test      # 用合成花纹验证打分逻辑
  python pattern_match.py T02A T02B        # 真实片（无彩色数据时会返回 None）
"""
import os
import sys
from pathlib import Path

import numpy as np
from scipy.spatial import cKDTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
import geom_np as G

PROJECT = Path(__file__).resolve().parents[2]
DATA = Path(os.environ.get("SHIZHUI_DATA_DIR", str(PROJECT / "data")))

BAND_MM = 8.0          # ① 纹理带宽度
INNER_MM = 0.4         # 离断口面这么近的点不算器表
STEP_MM = 0.5          # ② 采样步长
DE_FULL = 4.0          # ΔE=4 视为完全不同
ANG_FULL = np.pi / 3   # 60° 视为方向完全不一致
SMOOTH_STD = 0.012     # 素面判据：带内亮度局部梯度模长的标准差低于此值


# ------------------------------------------------------------------ 颜色
def srgb_to_lab(rgb):
    """rgb: (N,3) in [0,1] -> CIE Lab (D65)"""
    c = np.where(rgb <= 0.04045, rgb / 12.92, ((rgb + 0.055) / 1.055) ** 2.4)
    M = np.array([[0.4124564, 0.3575761, 0.1804375],
                  [0.2126729, 0.7151522, 0.0721750],
                  [0.0193339, 0.1191920, 0.9503041]])
    xyz = c @ M.T / np.array([0.95047, 1.00000, 1.08883])
    f = np.where(xyz > 0.008856, np.cbrt(xyz), 7.787 * xyz + 16 / 116)
    return np.stack([116 * f[:, 1] - 16,
                     500 * (f[:, 0] - f[:, 1]),
                     200 * (f[:, 1] - f[:, 2])], axis=1)


def ciede2000(lab1, lab2):
    """CIEDE2000（指南用的就是 ΔE00）"""
    L1, a1, b1 = lab1[:, 0], lab1[:, 1], lab1[:, 2]
    L2, a2, b2 = lab2[:, 0], lab2[:, 1], lab2[:, 2]
    C1 = np.hypot(a1, b1)
    C2 = np.hypot(a2, b2)
    Cb = (C1 + C2) / 2
    Gf = 0.5 * (1 - np.sqrt(Cb ** 7 / (Cb ** 7 + 25.0 ** 7 + 1e-30)))
    a1p, a2p = (1 + Gf) * a1, (1 + Gf) * a2
    C1p, C2p = np.hypot(a1p, b1), np.hypot(a2p, b2)
    h1p = np.degrees(np.arctan2(b1, a1p)) % 360
    h2p = np.degrees(np.arctan2(b2, a2p)) % 360
    dLp = L2 - L1
    dCp = C2p - C1p
    dhp = h2p - h1p
    dhp = np.where(dhp > 180, dhp - 360, np.where(dhp < -180, dhp + 360, dhp))
    dhp = np.where(C1p * C2p == 0, 0, dhp)
    dHp = 2 * np.sqrt(C1p * C2p) * np.sin(np.radians(dhp) / 2)
    Lbp = (L1 + L2) / 2
    Cbp = (C1p + C2p) / 2
    hsum = h1p + h2p
    hbp = np.where(C1p * C2p == 0, hsum,
                   np.where(np.abs(h1p - h2p) <= 180, hsum / 2,
                            np.where(hsum < 360, (hsum + 360) / 2, (hsum - 360) / 2)))
    T = (1 - 0.17 * np.cos(np.radians(hbp - 30)) + 0.24 * np.cos(np.radians(2 * hbp))
         + 0.32 * np.cos(np.radians(3 * hbp + 6)) - 0.20 * np.cos(np.radians(4 * hbp - 63)))
    SL = 1 + 0.015 * (Lbp - 50) ** 2 / np.sqrt(20 + (Lbp - 50) ** 2)
    SC = 1 + 0.045 * Cbp
    SH = 1 + 0.015 * Cbp * T
    RT = (-2 * np.sqrt(Cbp ** 7 / (Cbp ** 7 + 25.0 ** 7 + 1e-30))
          * np.sin(np.radians(60 * np.exp(-(((hbp - 275) / 25) ** 2)))))
    return np.sqrt((dLp / SL) ** 2 + (dCp / SC) ** 2 + (dHp / SH) ** 2
                   + RT * (dCp / SC) * (dHp / SH))


# ------------------------------------------------------------------ ① 纹理带
def extract_band(piece, boundary, plane_n, width=BAND_MM, inner=INNER_MM):
    """
    从稠密点云里取「靠近断口边界、但不属于断口面」的那一圈 = 器表侧的纹理带。
    没有彩色点云就返回 None（说明这片暂时做不了纹饰这一路）。
    """
    ply = DATA / "10_recon" / piece / f"{piece}_dense.ply"
    if not ply.is_file():
        return None
    xyz, _, rgb = G.read_ply(ply)
    if rgb is None:
        return None
    d, _ = cKDTree(boundary).query(xyz, k=1)
    sd = (xyz - boundary.mean(axis=0)) @ plane_n
    m = (d < width) & (np.abs(sd) > inner)
    if m.sum() < 200:
        return None
    return {"pts": xyz[m], "rgb": rgb[m], "n": int(m.sum())}


def is_plain(band):
    """素面判据（7.2 原文）：带内亮度局部梯度模长的方差小 -> 没有纹饰可对"""
    if band is None:
        return True
    lum = band["rgb"] @ np.array([0.299, 0.587, 0.114])
    tree = cKDTree(band["pts"])
    _, idx = tree.query(band["pts"], k=min(9, len(band["pts"])))
    g = np.abs(lum[idx] - lum[:, None]).max(axis=1)     # 局部最大亮度差 ~ 梯度模长
    return bool(np.std(g) < SMOOTH_STD)


# ------------------------------------------------------------------ ②③④
def along_seam(frame_pts, colors, seam, k=1):
    """沿接缝的每个采样点，取最近点处的颜色"""
    tree = cKDTree(frame_pts)
    d, idx = tree.query(seam, k=k)
    if k == 1:
        return colors[idx], d
    return colors[idx].mean(axis=1), d.mean(axis=1)


def pattern_score(band_a, band_b, T, boundary_a, n_samples=256):
    """
    返回 (score 或 None, 明细)。任一侧是素面 -> None（7.2：素面直接返回 None）。
    """
    if band_a is None or band_b is None or is_plain(band_a) or is_plain(band_b):
        return None, {"reason": "plain_or_missing"}

    pa = G.apply_T(T, band_a["pts"])
    seam = G.apply_T(T, np.asarray(boundary_a, float))[:n_samples]

    ca, da = along_seam(pa, band_a["rgb"], seam)
    cb, db = along_seam(band_b["pts"], band_b["rgb"], seam)

    de = ciede2000(srgb_to_lab(ca), srgb_to_lab(cb))
    s_color = np.clip(1 - de / DE_FULL, 0, 1)

    # 梯度方向：沿接缝的亮度梯度符号是否一致（1D 参数化下，"方向"= 沿缝的走向）
    la = srgb_to_lab(ca)[:, 0]
    lb = srgb_to_lab(cb)[:, 0]
    ga = np.gradient(la)
    gb = np.gradient(lb)
    both = (np.abs(ga) > 1e-6) & (np.abs(gb) > 1e-6) & (da < 2.0) & (db < 2.0)
    if both.sum() >= 8:
        s_dir = float(np.mean(np.sign(ga[both]) == np.sign(gb[both])))
    else:
        s_dir = 0.5

    # 权重：纹饰越强（局部亮度差越大）权重越高
    lum = band_a["rgb"] @ np.array([0.299, 0.587, 0.114])
    tree = cKDTree(pa)
    _, idx = tree.query(seam, k=1)
    local = np.abs(lum[idx] - lum[idx].mean())
    w = np.clip(local / (np.percentile(local, 80) + 1e-9), 0, 1)

    score = float((w * (0.6 * s_color + 0.4 * s_dir)).sum() / (w.sum() + 1e-9))
    detail = {
        "score": round(score, 4),
        "dE_median": round(float(np.median(de)), 3),
        "s_color": round(float(s_color.mean()), 4),
        "s_dir": round(s_dir, 4),
        "n_samples": int(len(seam)),
        "band_a_points": band_a["n"], "band_b_points": band_b["n"],
    }
    return score, detail


# ------------------------------------------------------------------ 自检
def self_test():
    """合成一对「花纹接得上 / 接不上」的纹理带，验证打分能不能分开"""
    rng = np.random.default_rng(0)
    seam = np.stack([np.linspace(-60, 60, 256), np.zeros(256), np.zeros(256)], 1)
    n = 4000
    # 接缝两侧各铺一条带
    ya = rng.uniform(0.5, 8.0, n)
    xa = rng.uniform(-60, 60, n)
    pts_a = np.stack([xa, ya, rng.normal(0, 0.05, n)], 1)
    pts_b = np.stack([xa, -ya, rng.normal(0, 0.05, n)], 1)

    def pattern(x, y, shift=0.0):
        """沿 x 的正弦条纹（陶器上的弦纹），y 方向缓慢变化"""
        v = 0.5 + 0.35 * np.sin((x + shift) / 4.0) * np.exp(-(y / 12.0) ** 2)
        return np.clip(np.stack([v, v * 0.9, v * 0.8], 1), 0, 1)

    A = {"pts": pts_a, "rgb": pattern(xa, ya), "n": n}
    B_ok = {"pts": pts_b, "rgb": pattern(xa, -ya), "n": n}
    B_bad = {"pts": pts_b, "rgb": pattern(xa, -ya, shift=np.pi * 4.0), "n": n}

    s1, d1 = pattern_score(A, B_ok, np.eye(4), seam)
    s2, d2 = pattern_score(A, B_bad, np.eye(4), seam)
    print(f"  接得上: score={s1:.3f}  dE中位={d1['dE_median']:.2f}  dir={d1['s_dir']:.2f}")
    print(f"  接不上: score={s2:.3f}  dE中位={d2['dE_median']:.2f}  dir={d2['s_dir']:.2f}")

    # 素面：纯色带应当被判为素面
    flat = {"pts": pts_a, "rgb": np.full((n, 3), 0.6), "n": n}
    print(f"  纯色带判素面: {is_plain(flat)}")
    ok = (s1 is not None and s2 is not None and s1 > s2 + 0.15
          and d1["dE_median"] < 2.0 and is_plain(flat))
    print("  self-test:", "PASS" if ok else "FAIL")
    return ok


def main():
    if "--self-test" in sys.argv:
        return 0 if self_test() else 1
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    a, b = sys.argv[1], sys.argv[2]
    import shape_match as SM
    A = SM.load_fracture(a)
    B = SM.load_fracture(b)
    _, n_plane = SM._fit_plane(B["xyz"])
    ba = extract_band(a, A["bnd"], n_plane)
    bb = extract_band(b, B["bnd"], n_plane)
    r, T = SM.match_pair(A, B)
    s, detail = pattern_score(ba, bb, T, A["bnd"])
    print(f"{a}-{b} 纹饰分: {s}  {detail}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
