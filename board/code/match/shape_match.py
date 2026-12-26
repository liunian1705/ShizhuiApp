#!/usr/bin/env python
"""
7.1 形证据：断口互补 —— 三步法。

  ① 轮廓粗配准：断口边界曲率序列 + 「翻转 × 循环移位」搜索，给 ICP 一个初值
  ② 面片精配准：point-to-plane ICP（只用断口面片，不用整片）
  ③ 互补性检验：有符号距离 + 法向夹角 + 穿透检测

全部 numpy + scipy，板端可跑（8.3）。阈值取自 7.1.4 表格。

用法：
  python shape_match.py T02A T02B          # 单对
  python shape_match.py T02A T02B T02C     # 两两
"""
import argparse
import json
import os
import sys
import time
from pathlib import Path

import numpy as np
from scipy.spatial import cKDTree
from scipy.spatial.transform import Rotation

sys.path.insert(0, str(Path(__file__).resolve().parent))
import geom_np as G

PROJECT = Path(__file__).resolve().parents[2]
DATA = Path(os.environ.get("SHIZHUI_DATA_DIR", str(PROJECT / "data")))

# 8.6 优化：板端加载时采样点数。ICP 内部本来就会降到 8k 点，15 万点纯属浪费。
# 板上实测（3 候选）：60k=5.5s/贴合88%  100k=9.6s/96%  150k=17.3s/100%
# 取 100k：贴合率留足余量，6 候选约 17-19 s，卡在 30 s 预算内。
N_SAMPLE = int(os.environ.get("SHIZHUI_N_SAMPLE", "100000"))

# 7.1.4 的三个判据
TH_FIT_RATIO = 0.80        # |d| < 0.3 mm 的点占比
TH_RMSE = 0.5              # mm
TH_NORMAL_DEG = 150.0      # 法向夹角中位数
TH_PENETRATION = 0.10      # d < -0.5 mm 的占比
TH_CONTACT = 0.50          # 边界接触比例（7.1.5 ②）：低于此判为尺寸/形状不符
BAND = 0.3                 # 贴合带宽
PENET = -0.5
ICP_DOWN = 8000            # 8.6：ICP 前降采样到 8000 点
MAX_CORR = 3.0             # 7.1.3：初值可能差几毫米


def oriented_normals(xyz):
    """PCA 法向 + 统一朝向面片拟合平面的法向。符号必须确定，否则 ICP 和符号距离全错。"""
    n = G.estimate_normals(xyz, k=min(24, len(xyz)))
    c0, n0 = _fit_plane(xyz)
    n[n @ n0 < 0] *= -1
    return n


def load_fracture(piece):
    d = DATA / "30_fracture" / piece
    ply = d / "fracture.ply"
    bj = d / "boundary.json"
    if not ply.is_file():
        raise SystemExit(f"{piece} 没有 fracture.ply，先跑 fracture.py {piece} all")
    xyz, _, faces = G.read_ply_full(ply)
    if faces is not None and len(faces) > 0:
        pts = G.sample_surface(xyz, faces, N_SAMPLE)    # 与网格细分程度无关
    else:
        pts = xyz
    n = G.estimate_normals(pts, k=min(24, len(pts)))
    # PCA 只给方向不给朝向，符号是随机的；断口面片近似平面，统一朝向拟合平面
    # 的法向，否则「法向夹角」和「有符号距离」全都没有意义（实测夹角会变成 88°）
    c0, n0 = _fit_plane(pts)
    n[n @ n0 < 0] *= -1
    b = json.loads(bj.read_text(encoding="utf-8"))
    bnd = np.array(b["boundary"], float)
    return {"id": piece, "xyz": pts, "n": n, "bnd": bnd,
            "perimeter": b["perimeter_mm"], "area": b["area_mm2"] if "area_mm2" in b else None}


def _fit_plane(pts):
    c = pts.mean(axis=0)
    cc = pts - c
    w, v = np.linalg.eigh(cc.T @ cc)
    n = v[:, 0]
    return c, n / (np.linalg.norm(n) + 1e-12)


def _axis_rot(axis, ang):
    a = axis / (np.linalg.norm(axis) + 1e-12)
    K = np.array([[0, -a[2], a[1]], [a[2], 0, -a[0]], [-a[1], a[0], 0]])
    return np.eye(3) + np.sin(ang) * K + (1 - np.cos(ang)) * (K @ K)


def coarse_align(PA, PB, n_steps=24):
    """
    7.1.2 的粗配准，但用「物理约束 + 面内旋转搜索」代替曲率移位搜索。

    为什么改：断口边界常常是**近似正圆**（陶片、罐壁），曲率序列恒为常数，
    「翻转 × 循环移位」的假设空间完全退化——实测歧义度 1.000，Kabsch 会给出
    一个把断口转成 75° 的错误初值。

    物理上是确定的：两片要咬合，A 的断口法向必须与 B 的相反，只剩一个面内转角未知。
    所以：法向反向对齐 → 质心重合 → 面内搜转角（边界平均最近距离最小）。

    返回 (T0, 最优代价, 歧义度)。歧义度 = 远处转角的最优代价 / 全局最优代价，
    接近 1 说明这块断口在面内近似旋转对称，几何上没有唯一解（7.1.5）。
    """
    ca, na = _fit_plane(PA)
    cb, nb = _fit_plane(PB)

    R0 = Rotation.align_vectors([-nb], [na])[0].as_matrix()
    T_base = np.eye(4)
    T_base[:3, :3] = R0
    T_base[:3, 3] = cb - R0 @ ca

    tree = cKDTree(PB)
    scored = []
    for k in range(n_steps):
        ang = 2 * np.pi * k / n_steps
        Rz = _axis_rot(nb, ang)
        T = np.eye(4)
        T[:3, :3] = Rz
        T[:3, 3] = cb - Rz @ cb
        T = T @ T_base
        d = tree.query(G.apply_T(T, PA), k=1)[0]
        scored.append((float(np.mean(np.minimum(d, 5.0))), ang, T))
    scored.sort(key=lambda x: x[0])
    best_cost, best_ang, T0 = scored[0]

    # 歧义度：只有转角相差 ≥ 90° 的解才算"另一个可能"
    far = [c for c, a, _ in scored
           if min(abs(a - best_ang), 2 * np.pi - abs(a - best_ang)) > np.pi / 2]
    ambiguity = float((min(far) if far else best_cost) / (best_cost + 1e-12))
    return T0, best_cost, ambiguity


def complementarity(src, tgt, tgt_n, T, A_n, bnd_a, bnd_b):
    """7.1.4：三个判据，缺一不可"""
    p = G.apply_T(T, src)
    sd, idx = G.signed_distance(p, tgt, tgt_n)
    fit_ratio = float(np.mean(np.abs(sd) < BAND))
    rmse = float(np.sqrt(np.mean(np.minimum(np.abs(sd), 1.0) ** 2)))
    penetration = float(np.mean(sd < PENET))
    # 法向：A 的法向转到 B 的坐标系，与最近点法向比
    na = A_n @ T[:3, :3].T
    cos = np.clip(np.einsum("ij,ij->i", na, tgt_n[idx]), -1, 1)
    normal_deg = float(np.degrees(np.arccos(np.clip(np.median(cos), -1, 1))))

    # 边界接触（7.1.5 ② / 6.3 的周长约束）：只靠点到面距离分不出「小圆盘躺在
    # 大圆盘里」——那种配准的贴合率也能到 96%。真相邻的两片，边界必须基本重合。
    pa = G.apply_T(T, bnd_a)
    d_b = cKDTree(bnd_b).query(pa, k=1)[0]
    contact = float(np.mean(d_b < 1.0))
    return {
        "fit_ratio": round(fit_ratio, 4),
        "rmse_mm": round(rmse, 4),
        "penetration": round(penetration, 4),
        "normal_median_deg": round(normal_deg, 1),
        "boundary_contact": round(contact, 4),
        "boundary_dist_p50_mm": round(float(np.median(d_b)), 3),
    }


def score_shape(m, ambiguous):
    """把三个判据压成一个 [0,1] 分（7.4 的 s_shape）"""
    s_fit = np.clip(1.0 - m["rmse_mm"] / 1.0, 0, 1) * np.clip(m["fit_ratio"] / TH_FIT_RATIO, 0, 1)
    s_norm = np.clip((m["normal_median_deg"] - 120.0) / 50.0, 0, 1)
    s_pen = np.clip(1.0 - m["penetration"] / TH_PENETRATION, 0, 1)
    s_con = np.clip(m["boundary_contact"] / 0.9, 0, 1)
    s = 0.35 * s_fit + 0.22 * s_norm + 0.13 * s_pen + 0.30 * s_con
    if ambiguous:
        s *= 0.5
    return float(round(s, 4))


def match_pair(A, B, verbose=True):
    t0 = time.time()
    PA, PB = A["bnd"], B["bnd"]
    T0, c_best, ambiguity = coarse_align(PA, PB)
    ambiguous = ambiguity > 0.80

    # ② ICP：只用断口面片，先降采样
    src = G.voxel_down(A["xyz"], max(0.2, np.ptp(A["xyz"], axis=0).max() / 60))
    if len(src) > ICP_DOWN:
        src = src[np.linspace(0, len(src) - 1, ICP_DOWN).astype(int)]
    tgt = G.voxel_down(B["xyz"], max(0.2, np.ptp(B["xyz"], axis=0).max() / 60))
    if len(tgt) > ICP_DOWN * 3:
        tgt = tgt[np.linspace(0, len(tgt) - 1, ICP_DOWN * 3).astype(int)]
    T_fine, st = G.icp_point_to_plane(src, tgt, oriented_normals(tgt),
                                      T0=T0, max_corr=MAX_CORR, iters=80)

    m = complementarity(A["xyz"], B["xyz"], B["n"], T_fine, A["n"], A["bnd"], B["bnd"])
    ok = (m["fit_ratio"] >= TH_FIT_RATIO and m["rmse_mm"] <= TH_RMSE
          and m["normal_median_deg"] >= TH_NORMAL_DEG and m["penetration"] <= TH_PENETRATION
          and m["boundary_contact"] >= TH_CONTACT)
    res = {
        "a": A["id"], "b": B["id"],
        "accepted": bool(ok),
        "score": score_shape(m, ambiguous),
        # 未按「歧义」折半的匹配强度：歧义说的是「方向定不下来」，
        # 和「贴得有多好」是两件事，报告里要分开显示
        "score_raw": score_shape(m, False),
        **m,
        "coarse_cost": round(c_best, 5),
        "ambiguity": round(ambiguity, 3),
        "ambiguous": bool(ambiguous),
        "icp": st,
        "T": T_fine.round(6).tolist(),
        "elapsed_ms": int((time.time() - t0) * 1000),
    }
    if verbose:
        flag = "接受" if ok else "拒绝"
        print(f"  {A['id']}-{B['id']}: {flag} score={res['score']:.3f}  "
              f"贴合 {m['fit_ratio']*100:.0f}%  RMSE {m['rmse_mm']:.3f}mm  "
              f"法向 {m['normal_median_deg']:.0f}°  穿透 {m['penetration']*100:.0f}%  "
              f"边界 {m['boundary_contact']*100:.0f}%  "
              f"{'[歧义]' if ambiguous else ''} {res['elapsed_ms']}ms")
    return res, T_fine


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("pieces", nargs="+")
    ap.add_argument("--out", default=None)
    a = ap.parse_args()

    fr = {p: load_fracture(p) for p in a.pieces}
    rows = []
    for i in range(len(a.pieces)):
        for j in range(i + 1, len(a.pieces)):
            r, _ = match_pair(fr[a.pieces[i]], fr[a.pieces[j]])
            rows.append(r)
    if a.out:
        Path(a.out).write_text(json.dumps(rows, indent=2, ensure_ascii=False), encoding="utf-8")
        print("wrote", a.out)


if __name__ == "__main__":
    main()
