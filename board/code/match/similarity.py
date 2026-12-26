#!/usr/bin/env python
"""
7.1 的无尺度版本：相似变换（旋转 3 + 平移 3 + 缩放 1 = 7 自由度）配准。

为什么需要它（对应采集方案的「方案 3」）：
  方案 2 靠参照物（A4 纸/银行卡）把像素换算成毫米。没有参照物时，每片碎片各自
  带一个**未知且互不相干**的尺度（SfM 本来就是尺度无关的），两片的相对尺度未知，
  刚性 ICP（6 自由度）配不上。

  但两片断了的东西，**断口曲线是同一条**。所以：
    ① 粗估尺度  s0 ≈ 周长_B / 周长_A        （断口是同一条曲线，周长比就是尺度比）
    ② 精修     相似变换 ICP（Umeyama 闭式解，每次迭代把 s,R,t 一起解出来）
    ③ 判定     全部阈值改成**相对量**（按碎片特征长度归一化）

用法：
    python similarity.py --self-test T02A T02B     # 缩放扰动实验
    python similarity.py T02A T02B                 # 单对
"""
import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np
from scipy.spatial import cKDTree
from scipy.spatial.transform import Rotation

sys.path.insert(0, str(Path(__file__).resolve().parent))
import geom_np as G
import shape_match as SM

# 相似变换版的判据阈值：全部按「特征长度」的百分比给，不再写死 mm
# （对应原版的 BAND=0.3mm / RMSE<0.5mm / 边界 1.0mm，在 100mm 碎片上都是 0.3%–1%）
REL_BAND = 0.003          # 贴合带：±0.3% 特征长度
REL_RMSE = 0.005          # RMSE < 0.5%
REL_CONTACT = 0.010       # 边界接触 < 1%
TH_FIT_RATIO = 0.80
TH_NORMAL_DEG = 150.0
TH_PENETRATION = 0.10
TH_CONTACT = 0.50
TH_SCALE_MIN, TH_SCALE_MAX = 0.5, 2.0     # 尺度比合理性区间


def umeyama(P, Q, with_scale=True):
    """求 s, R, t 使 sum |s R p + t - q|^2 最小（Umeyama 1991 闭式解）"""
    n = len(P)
    mu_p, mu_q = P.mean(0), Q.mean(0)
    X, Y = P - mu_p, Q - mu_q
    Sigma = (Y.T @ X) / n
    U, D, Vt = np.linalg.svd(Sigma)
    S = np.eye(3)
    if np.linalg.det(U) * np.linalg.det(Vt) < 0:
        S[2, 2] = -1.0
    R = U @ S @ Vt
    if with_scale:
        var_p = (X ** 2).sum() / n
        s = float(np.trace(np.diag(D) @ S) / max(var_p, 1e-12))
    else:
        s = 1.0
    t = mu_q - s * (R @ mu_p)
    return s, R, t


def apply_S(s, R, t, P):
    return s * (P @ R.T) + t


def icp_similarity(src, tgt, T0=None, iters=60, max_corr=0.05, tol=1e-7, fix_scale=False):
    """相似变换 ICP。T0=(s,R,t)；max_corr 是相对特征长度的对应点上限。"""
    tree = cKDTree(tgt)
    if T0 is None:
        s, R, t = 1.0, np.eye(3), np.zeros(3)
    else:
        s, R, t = T0
    s0_fixed = s
    prev = None
    used = 0
    for _ in range(iters):
        P = apply_S(s, R, t, src)
        d, idx = tree.query(P, k=1)
        keep = d < max_corr
        used = int(keep.sum())
        if used < 20:
            break
        s2, R2, t2 = umeyama(src[keep], tgt[idx[keep]], with_scale=not fix_scale)
        if fix_scale:
            s2 = s0_fixed
        s2 = float(np.clip(s2, 0.2, 5.0))
        s, R, t = s2, R2, t2
        err = float(np.sqrt(np.mean(d[keep] ** 2)))
        if prev is not None and abs(prev - err) < tol:
            break
        prev = err
    P = apply_S(s, R, t, src)
    d, idx = tree.query(P, k=1)
    return (s, R, t), {"rmse": float(np.sqrt(np.mean(np.minimum(d, 1.0) ** 2))),
                       "used": used, "n": int(len(src))}


def to_T(s, R, t):
    T = np.eye(4)
    T[:3, :3] = s * R
    T[:3, 3] = t
    return T



def coarse_candidates(PA, PB, n_steps=24, top=3):
    """罗列粗配准的前 top 个候选（面内转角有歧义时，光取最优会掉进错误盆地）"""
    ca, na = SM._fit_plane(PA)
    cb, nb = SM._fit_plane(PB)
    R0 = Rotation.align_vectors([-nb], [na])[0].as_matrix()
    T_base = np.eye(4)
    T_base[:3, :3] = R0
    T_base[:3, 3] = cb - R0 @ ca

    tree = cKDTree(PB)
    scored = []
    for k in range(n_steps):
        ang = 2 * np.pi * k / n_steps
        Rz = SM._axis_rot(nb, ang)
        T = np.eye(4)
        T[:3, :3] = Rz
        T[:3, 3] = cb - Rz @ cb
        T = T @ T_base
        d = tree.query(G.apply_T(T, PA), k=1)[0]
        scored.append((float(np.mean(np.minimum(d, 5.0))), T))
    scored.sort(key=lambda x: x[0])
    return scored[:top]


def char_length(piece):
    """特征长度：断口面片包围盒的对角线（尺度归一化用）"""
    xyz = piece["xyz"]
    return float(np.linalg.norm(xyz.max(0) - xyz.min(0)))


def complementarity_rel(A, B, T, c):
    """相似变换版的互补性检验：所有长度阈值按 c（特征长度）归一化"""
    p = G.apply_T(T, A["xyz"])
    sd, idx = G.signed_distance(p, B["xyz"], B["n"])
    fit_ratio = float(np.mean(np.abs(sd) < REL_BAND * c))
    rmse = float(np.sqrt(np.mean(np.minimum(np.abs(sd), c) ** 2)))
    penetration = float(np.mean(sd < -TH_PENETRATION * c / 100.0))
    na = A["n"] @ T[:3, :3].T
    na /= np.linalg.norm(na, axis=1, keepdims=True) + 1e-12
    cos = np.clip(np.einsum("ij,ij->i", na, B["n"][idx]), -1, 1)
    normal_deg = float(np.degrees(np.arccos(np.clip(np.median(cos), -1, 1))))
    pa = G.apply_T(T, A["bnd"])
    d_b = cKDTree(B["bnd"]).query(pa, k=1)[0]
    contact = float(np.mean(d_b < REL_CONTACT * c))
    return {"fit_ratio": fit_ratio, "rmse": rmse, "penetration": penetration,
            "normal_deg": normal_deg, "boundary_contact": contact}


def match_pair_simfree(A, B, verbose=True):
    """无尺度匹配：周长比定初值 → 旋转搜索 → 相似 ICP 精修"""
    t0 = time.time()
    c = char_length(A)
    cB = char_length(B)

    # ① 周长比给尺度初值（断口是同一条曲线）
    # 方向别搞反：要的是「把 A 放大到什么程度才等于 B」，所以是 perim_B/perim_A
    s_peri = float(B["perimeter"] / max(A["perimeter"], 1e-9))
    s_chord = float(cB / max(c, 1e-9))
    s0 = float(np.sqrt(s_peri * s_chord))       # 两个估计的几何平均，抗噪

    # ② 粗配准：先把 A 按 s0 缩放，再用现成的「法向反平行 + 面内旋转搜索」
    #    coarse_align 返回 (T0, cost, ambiguity)，T0 作用在 s0*A 上
    PA = A["xyz"] * s0
    cands = coarse_candidates(PA, B["xyz"], n_steps=24, top=3)

    # ③ 前 3 个转角各跑一次相似 ICP，按互补性选最好的
    best = None
    for _cost, T0_coarse in cands:
        R0 = T0_coarse[:3, :3]
        t0v = T0_coarse[:3, 3]
        (s, R, t), _st = icp_similarity(A["xyz"], B["xyz"], T0=(s0, R0, t0v),
                                        max_corr=0.08 * c)
        T = to_T(s, R, t)
        mm = complementarity_rel(A, B, T, c)
        key = (mm["boundary_contact"], mm["fit_ratio"], -mm["rmse"])
        if best is None or key > best[0]:
            best = (key, s, T, mm)
    _k, s, T, m = best

    # 初值若没进对盆地（近圆断口常见），换成倒数再试一次，取更好的
    if m["boundary_contact"] < TH_CONTACT or m["fit_ratio"] < TH_FIT_RATIO:
        for _cost, T0_coarse in coarse_candidates(A["xyz"] * (1.0 / s0), B["xyz"], 24, 2):
            R0 = T0_coarse[:3, :3]
            t0v = T0_coarse[:3, 3]
            (s2, R2, t2), _ = icp_similarity(A["xyz"], B["xyz"],
                                             T0=(1.0 / s0, R0, t0v), max_corr=0.08 * c)
            T2 = to_T(s2, R2, t2)
            m2 = complementarity_rel(A, B, T2, c)
            key2 = (m2["boundary_contact"], m2["fit_ratio"], -m2["rmse"])
            if key2 > (m["boundary_contact"], m["fit_ratio"], -m["rmse"]):
                s, T, m = s2, T2, m2
    # 尺度可辨识性：几何上定不了尺度就别硬判（「拒答」该发力处就在这里）
    cheap_ok = (m["fit_ratio"] >= TH_FIT_RATIO and m["rmse"] <= REL_RMSE * c
                and m["normal_deg"] >= TH_NORMAL_DEG
                and m["penetration"] <= TH_PENETRATION
                and m["boundary_contact"] >= TH_CONTACT)
    # 可辨识度探针要额外跑 6 次 ICP，只在「便宜判据已经通过」时才付出这个代价
    # （多数误配对会在这一步之前就被刷掉，整体耗时才不会被拖垮）
    if cheap_ok:
        # 探针网格要围绕「拟合出来的尺度」，不能固定围绕 1——
        # 否则真实尺度偏离 1 较远时，极小值会顶在网格边界上被误判为不可辨识
        grid = [s * k for k in (0.85, 0.92, 1.00, 1.09, 1.18, 1.28)]
        sharp, why = identifiability(scale_curve(A, B, grid, c))
    else:
        sharp, why = 0.0, "便宜判据未过，跳过可辨识度探针"
    ok = (sharp >= 2.0 and m["fit_ratio"] >= TH_FIT_RATIO and m["rmse"] <= REL_RMSE * c
          and m["normal_deg"] >= TH_NORMAL_DEG
          and m["penetration"] <= TH_PENETRATION
          and m["boundary_contact"] >= TH_CONTACT
          and TH_SCALE_MIN <= s <= TH_SCALE_MAX)
    res = {"a": A["id"], "b": B["id"], "accepted": bool(ok),
           "scale": round(float(s), 4), "scale_init": round(s0, 4),
           "scale_sharpness": round(float(sharp), 3), "scale_reason": why,
           **{k: (round(v, 4) if isinstance(v, float) else v) for k, v in m.items()},
           "elapsed_ms": int((time.time() - t0) * 1000)}
    if verbose:
        print(f"  {A['id']}-{B['id']}: {'接受' if ok else '拒绝'}  s={s:.4f} "
              f"(初值 {s0:.4f})  贴合 {m['fit_ratio']*100:.0f}%  "
              f"RMSE {m['rmse']:.3f}  法向 {m['normal_deg']:.0f}°  "
              f"边界 {m['boundary_contact']*100:.0f}%")
    return res, T



def scale_curve(A, B, scales, c=None):
    """在给定尺度上分别做一次配准，返回每个尺度的残差。

    用途：判断「尺度是否可辨识」。如果残差随尺度变化很小（曲线是平的），
    说明这对碎片在相似变换下几乎等价（例如同为球面切下的圆盘），
    那么无论结果多好看，都不能据此下结论——必须明确拒答。
    """
    c = c if c is not None else char_length(A)
    out = []
    for sv in scales:
        A2 = dict(A)
        A2["xyz"] = A["xyz"] * sv
        A2["bnd"] = A["bnd"] * sv
        cands = coarse_candidates(A2["xyz"], B["xyz"], 24, 2)
        best = None
        for _cost, T0_coarse in cands:
            R0 = T0_coarse[:3, :3]
            t0v = T0_coarse[:3, 3]
            (sfix, R, t), _ = icp_similarity(A2["xyz"], B["xyz"],
                                             T0=(1.0, R0, t0v), max_corr=0.08 * c,
                                             fix_scale=True)
            T = to_T(1.0, R, t)          # 尺度被冻结在 sv，不再改
            mm = complementarity_rel(A2, B, T, c)
            key = (mm["boundary_contact"], mm["fit_ratio"], -mm["rmse"])
            if best is None or key > best[0]:
                best = (key, mm)
        out.append((sv, best[1]["rmse"], best[1]["fit_ratio"], best[1]["boundary_contact"]))
    return out


def identifiability(curve):
    """尺度可辨识度：必须是「内部极小 + 两侧明显抬升」。

    真配对的残差会随尺度**急剧**上升（断口几何只在正确尺度上才咬得严）；
    误配对的残差对尺度不敏感，极小点往往顶在搜索边界上——那说明的是
    「越小越好」，不是「这个尺度是对的」。

    返回 (score, 说明)；score >= 2.0 视为可辨识。
    """
    errs = np.array([c[1] for c in curve], float)
    i = int(np.argmin(errs))
    if i == 0 or i == len(errs) - 1:
        return 0.0, "极小值在搜索边界，尺度不可辨识"
    left, right = errs[i - 1], errs[i + 1]
    sharp = float(max(left, right) / max(errs[i], 1e-9))
    return sharp, ("可辨识" if sharp >= 2.0 else "残差对尺度不敏感")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("pieces", nargs="+")
    ap.add_argument("--self-test", action="store_true",
                    help="把第二片按 1.10 / 0.92 缩放，看能否复原尺度并仍判为接受")
    a = ap.parse_args()

    if a.self_test:
        A = SM.load_fracture(a.pieces[0])
        B = SM.load_fracture(a.pieces[1])
        print("=== 基准（未缩放）===")
        base, _ = match_pair_simfree(A, B)

        for k in (1.10, 0.92, 1.25):
            Bk = dict(B)
            Bk["xyz"] = B["xyz"] / k          # 人为把 B 缩小 k 分之一
            Bk["bnd"] = B["bnd"] / k
            Bk["perimeter"] = B["perimeter"] / k
            Bk["id"] = f"{B['id']}x{k:.2f}"
            print(f"=== 把 B 缩放 1/{k} 后 ===")
            r, _ = match_pair_simfree(A, Bk)
            print(f"    期望复原 s ≈ {base['scale']/k:.4f}，实测 {r['scale']:.4f}，"
                  f"误差 {abs(r['scale'] - base['scale']/k)/max(base['scale']/k,1e-9)*100:.2f}%")
        return

    fr = {p: SM.load_fracture(p) for p in a.pieces}
    for i in range(len(a.pieces)):
        for j in range(i + 1, len(a.pieces)):
            match_pair_simfree(fr[a.pieces[i]], fr[a.pieces[j]])


if __name__ == "__main__":
    main()
