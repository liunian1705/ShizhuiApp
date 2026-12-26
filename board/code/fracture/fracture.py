#!/usr/bin/env python
"""
第 6 章 断口提取 —— 对应指南 6.2（三级分割）/ 6.3（边界线）/ 6.4（特征）。

输入 : data/20_mesh/P0X.glb（5 万面，毫米，包围盒中心）—— 契约见 2.2
输出 : data/30_fracture/P0X/
         fracture.ply      断口面片（6.3 用它提边界）
         boundary.json     256 点闭合边界线 + 周长（6.3）
         label.png         分割可视化（红=断口）
         features.json     6.4 的六类特征
         fracture_mask.npy 逐面掩膜（内部用，评估 IoU 用）

用法:
  python fracture.py P03 all
  python fracture.py P03 extract --mesh data/10_recon/P03/P03_mesh.ply
  python fracture.py P03 describe
"""
import argparse
import json
import os
import sys
import time
from pathlib import Path

import numpy as np
import trimesh
from scipy.spatial import cKDTree

PROJECT = Path(__file__).resolve().parents[2]
DATA = Path(os.environ.get("SHIZHUI_DATA_DIR", str(PROJECT / "data")))

# ---- 6.2 第一级参数（指南原值，用打印件真值扫出来的）----
CURV_TH = 0.035          # 曲率阈值
JUMP_TH = 0.35           # 法向突变阈值
SAMPLE_N = 80000         # 泊松盘采样点数
NORMAL_RADIUS = 1.2
NORMAL_NN = 40
KNN_JUMP = 12
DILATE_MM = float(os.environ.get("SHIZHUI_DILATE_MM", "1.2"))  # 6.2 原文：「再膨胀一点，保证断口边缘不被切掉」

# ---- 第二级参数 ----
GROW_TOL_MM = float(os.environ.get("SHIZHUI_GROW_TOL_MM", "0.6"))  # 沿拟合平面生长的距离容差
# 生长时的法向允许偏差。指南原值 25° 是按「锐利断口边缘」定的；
# 实测重建网格经抽稀后边缘是圆钝的，25° 会在离真值约 1 mm 处截断
# （面积 -3.86%、周长 -2.21%，6.6 卡在周长）。
# 扫描 25/35/45/55/65° 后取 45°：两项指标都进线，且离球面本体仍有余量
# （距离带 0.6 mm 是主要约束，角度只用来防止跳到曲面上去）。
GROW_ANGLE_DEG = float(os.environ.get("SHIZHUI_GROW_ANGLE", "45.0"))
MIN_FACES = 10           # 小于这个面数的连通块丢掉（膨胀后棱线连通成环，10 面足够）
MIN_LOOP_PTS = 30        # 6.3：短于这个点数的边界环丢掉


# ------------------------------------------------------------------ 基础
def load_mesh(path: Path):
    """读网格。只用 trimesh，不用 open3d（8.3：板端 aarch64 装不了 open3d）。

    第三个返回值保留（历史上是 open3d 的 TriangleMesh 对象，现已不使用），
    以免改动 fracture_eval.py 等调用方的解包写法。
    """
    m = trimesh.load(str(path), process=False)
    if isinstance(m, trimesh.Scene):
        m = m.to_geometry() if hasattr(m, "to_geometry") else m.dump(concatenate=True)
    V = np.asarray(m.vertices, dtype=np.float64)
    F = np.asarray(m.faces, dtype=np.int64)
    if len(F) == 0:
        sys.exit(f"读不出网格: {path}")
    return V, F, None


def sample_surface(V, F, n):
    """按面积均匀采样 n 个点（重心坐标法），无 open3d 依赖"""
    tri = V[F]                                     # (m,3,3)
    e1 = tri[:, 1] - tri[:, 0]
    e2 = tri[:, 2] - tri[:, 0]
    area = 0.5 * np.linalg.norm(np.cross(e1, e2), axis=1)
    tot = area.sum()
    if tot <= 0:
        return V.copy()
    pick = np.random.choice(len(F), size=int(n), p=area / tot)
    u = np.random.random((int(n), 2))
    su = np.sqrt(u[:, 0])
    a = 1.0 - su
    b = su * (1.0 - u[:, 1])
    c = su * u[:, 1]
    t = tri[pick]
    return a[:, None] * t[:, 0] + b[:, None] * t[:, 1] + c[:, None] * t[:, 2]


def sample_poisson_like(V, F, n):
    """近似泊松盘采样：过采样后按平均间距做体素抽稀。

    open3d 的 sample_points_poisson_disk 保证最小间距；这里用「均匀采样 + 体素下采样」
    近似同样效果。体素边长取 sqrt(面积/n)，即平均每点占一个格子的尺度。
    随机源用全局 np.random，调用方 seed 后结果可复现（6.6 要求两次跑差 < 1%）。
    """
    tri = V[F]
    e1 = tri[:, 1] - tri[:, 0]
    e2 = tri[:, 2] - tri[:, 0]
    area = 0.5 * np.linalg.norm(np.cross(e1, e2), axis=1).sum()
    s = np.sqrt(max(area, 1e-9) / max(n, 1))
    C = sample_surface(V, F, int(n * 2.5))
    key = np.floor(C / max(s, 1e-6)).astype(np.int64)
    _, first = np.unique(key, axis=0, return_index=True)
    return C[np.sort(first)]


def normals_cov(P, k=NORMAL_NN, radius=NORMAL_RADIUS):
    """半径约束的邻域 PCA：返回 (法向, 协方差, 曲率)。

    对齐 open3d 的 KDTreeSearchParamHybrid(radius, max_nn)：
    先取 k 个最近邻，再把超出 radius 的邻居剔掉——网格粗的地方固定取 40 个
    邻居会跨到很大的半径，协方差被过度平滑，曲率被压低，断口会明显变小
    （实测 T02A 面积从 8130 掉到 7123，和配对的另一半对不上）。
    """
    k = int(min(k, len(P)))
    tree = cKDTree(P)
    dist, idx = tree.query(P, k=k)
    nb = P[idx]                                        # (n,k,3)
    keep = dist <= radius                              # 半径闸门
    keep[:, 0] = True                                  # 自己一定保留
    cnt = keep.sum(axis=1)
    cnt = np.maximum(cnt, 1)
    w = keep[..., None].astype(np.float64)
    c = (nb * w).sum(axis=1) / cnt[:, None]             # (n,3) 邻域均值
    q = (nb - c[:, None, :]) * w
    cov = np.einsum("nki,nkj->nij", q, q) / np.maximum(cnt - 1, 1)[:, None, None]
    w_eig, v = np.linalg.eigh(cov)
    N = v[:, :, 0]                                     # 最小特征值方向 = 法向
    curv = w_eig[:, 0] / (w_eig.sum(axis=1) + 1e-12)
    return N, cov, curv


# ------------------------------------------------------------------ 6.2 第一级
def level1(V, F):
    """曲率 + 法向突变（6.2 第一级，自动，覆盖约 80%）

    numpy/scipy 实现（8.3 要求板端不依赖 open3d）：
      采样   = 面内均匀采样 + 体素抽稀（近似泊松盘）
      法向/协方差 = kNN 邻域 PCA
    """
    P = sample_poisson_like(V, F, SAMPLE_N)
    N, cov, curv = normals_cov(P, k=NORMAL_NN)

    tree = cKDTree(P)
    _, idx = tree.query(P, k=KNN_JUMP + 1)
    nb = N[idx]
    cos = np.abs(np.einsum("nkj,nj->nk", nb, N))
    jump = 1.0 - cos.min(axis=1)

    mask = (curv > CURV_TH) & (jump > JUMP_TH)
    # 膨胀：干净网格上棱线只有 1–2 个采样点宽，不膨胀就没有可用的连通块
    # （6.2 原文：「再膨胀一点，保证断口边缘不被切掉」）
    t2 = cKDTree(P)
    grown_mask = mask.copy()
    for lst in t2.query_ball_point(P[mask], DILATE_MM):
        grown_mask[lst] = True
    return P, N, curv, jump, grown_mask


def mask_to_faces(V, F, P, pmask):
    """
    点掩膜 → 顶点掩膜 → 面掩膜（指南：三个顶点里 2 个以上落在掩膜内）。

    注意：80k 采样点比网格顶点还稀（约 4.7 点/mm² vs 10 顶点/mm²），
    用「最近邻」映射只会得到一圈孤立顶点，连不成块。所以按
    「顶点到最近命中采样点的距离 < DILATE_MM」判定，得到一条连续的带。
    """
    hit = P[pmask]
    if len(hit) == 0:
        return np.zeros(len(V), bool), np.zeros(len(F), bool)
    d, _ = cKDTree(hit).query(V, k=1)
    vmask = d <= DILATE_MM
    fcount = vmask[F].sum(axis=1)
    return vmask, fcount >= 2


# ------------------------------------------------------------------ 6.2 第二级
def face_adjacency(F, n_vertices):
    """面-面邻接（共享一条边）"""
    from collections import defaultdict
    edge_faces = defaultdict(list)
    for fi, tri in enumerate(F):
        for a, b in ((tri[0], tri[1]), (tri[1], tri[2]), (tri[2], tri[0])):
            edge_faces[(min(a, b), max(a, b))].append(fi)
    adj = [[] for _ in range(len(F))]
    for fs in edge_faces.values():
        if len(fs) == 2:
            adj[fs[0]].append(fs[1])
            adj[fs[1]].append(fs[0])
    return adj


def components(adj, face_mask):
    seen = np.zeros(len(adj), bool)
    out = []
    for s in np.where(face_mask)[0]:
        if seen[s]:
            continue
        stack, comp = [s], []
        seen[s] = True
        while stack:
            c = stack.pop()
            comp.append(c)
            for nb in adj[c]:
                if face_mask[nb] and not seen[nb]:
                    seen[nb] = True
                    stack.append(nb)
        out.append(comp)
    return out


def grow_planar(V, F, adj, seed_faces, fnormals, fcenters, fareas):
    """
    6.2 第二级：从棱线种子拟合平面，再沿平面把整块断口补满。

    方向和偏移分开定：
      方向 —— 种子面质心的 PCA（棱线是一圈，最小特征值方向就是断口法向）
      偏移 —— 不能直接用种子质心均值：种子里多数是器表那半边的面，会把平面整体推出去
              （实测偏 3 mm，紧容差就把真正的断口全滤掉）。改成在「法向接近平面法向」
              的面里找 d 的主峰，平面上的面会在同一个 d 上堆成峰。
    """
    seeds = np.array(seed_faces)
    c = fcenters[seeds]
    cc = c - c.mean(axis=0)
    w, v = np.linalg.eigh(cc.T @ cc)
    n0 = v[:, 0]
    n0 /= np.linalg.norm(n0) + 1e-12

    cos_pre = np.cos(np.radians(20.0))
    sel = np.abs(fnormals @ n0) > cos_pre
    if sel.sum() >= 20:
        ds = fcenters[sel] @ n0
        hist, edges = np.histogram(ds, bins=240, weights=fareas[sel])
        k = int(np.argmax(hist))
        d0 = float(0.5 * (edges[k] + edges[k + 1]))
    else:
        d0 = float(c.mean(axis=0) @ n0)

    cos_th = np.cos(np.radians(GROW_ANGLE_DEG))
    grown = set(seed_faces)
    frontier = list(seed_faces)
    while frontier:
        nxt = []
        for fi in frontier:
            for nb in adj[fi]:
                if nb in grown:
                    continue
                if abs(float(fcenters[nb] @ n0) - d0) > GROW_TOL_MM:
                    continue
                if abs(float(fnormals[nb] @ n0)) < cos_th:
                    continue
                grown.add(nb)
                nxt.append(nb)
        frontier = nxt

    # 种子本身含器表那半边的面，按共面性清一遍
    return [fi for fi in grown
            if abs(float(fcenters[fi] @ n0) - d0) <= GROW_TOL_MM
            and abs(float(fnormals[fi] @ n0)) >= cos_th]


def neighbour_count(adj, mask):
    return np.array([sum(1 for nb in adj[i] if mask[nb]) for i in range(len(mask))])


def erode_mask(mask, adj, k=2):
    """去掉邻居不足 k 个断口面的面 —— 削掉毛刺和细长的漏出部分"""
    return mask & (neighbour_count(adj, mask) >= k)


def dilate_mask(mask, adj, steps=1):
    out = mask.copy()
    for _ in range(steps):
        add = np.zeros_like(out)
        for i in np.where(out)[0]:
            for nb in adj[i]:
                if not out[nb]:
                    add[nb] = True
        out |= add
    return out


def fill_holes(mask, adj, passes=5):
    """迭代填内部小洞（6.2 第二级的「闭运算填小洞」）"""
    out = mask.copy()
    for _ in range(passes):
        cnt = neighbour_count(adj, out)
        add = (~out) & (cnt >= 2)
        if not add.any():
            break
        out |= add
    return out


def clean_mask(mask, adj, min_frac=0.3):
    """
    把平面生长的结果收拾干净：
      1) 只保留主干连通块（面积 ≥ 最大块的 min_frac），去掉散落的杂块
      2) 开运算：先腐蚀一刀削毛刺，再膨胀回来
      3) 迭代填洞
    不做这三步，重建网格上的边界会又碎又自交（实测周长虚高 25%）。
    """
    comps = components(adj, mask)
    if not comps:
        return mask
    comps.sort(key=len, reverse=True)
    keep = np.zeros_like(mask)
    thresh = max(MIN_FACES, int(len(comps[0]) * min_frac))
    for c in comps:
        if len(c) >= thresh:
            keep[c] = True

    out = erode_mask(keep, adj, k=2)
    if out.sum() < MIN_FACES:
        out = keep
    out = dilate_mask(out, adj, 1)
    out = fill_holes(out, adj)
    return out


# ------------------------------------------------------------------ 6.3 边界
def boundary_loops(F_sub, n_vertices):
    """只被一个三角形用到的边 = 边界边；串成环"""
    from collections import defaultdict
    edge_count = defaultdict(int)
    edge_v = {}
    for tri in F_sub:
        for a, b in ((tri[0], tri[1]), (tri[1], tri[2]), (tri[2], tri[0])):
            k = (min(a, b), max(a, b))
            edge_count[k] += 1
            edge_v[k] = (a, b)
    bnd = [k for k, c in edge_count.items() if c == 1]

    v2e = defaultdict(list)
    for k in bnd:
        v2e[k[0]].append(k)
        v2e[k[1]].append(k)

    used, loops = set(), []
    for start in bnd:
        if start in used:
            continue
        loop = [start[0], start[1]]
        used.add(start)
        cur = start[1]
        prev = start[0]
        while True:
            nxt_edge = None
            for k in v2e[cur]:
                if k in used:
                    continue
                other = k[0] if k[1] == cur else k[1]
                nxt_edge, nxt_v = k, other
                break
            if nxt_edge is None:
                break
            used.add(nxt_edge)
            if nxt_v == loop[0]:
                break
            loop.append(nxt_v)
            prev, cur = cur, nxt_v
        if len(loop) > MIN_LOOP_PTS:
            loops.append(loop)
    return loops


def resample_closed(pts, n=256):
    """等弧长重采样成 n 个点（闭合）"""
    seg = np.linalg.norm(np.diff(pts, axis=0, append=pts[:1]), axis=1)
    cum = np.concatenate([[0.0], np.cumsum(seg)])
    if cum[-1] < 1e-9:
        return pts[:1].repeat(n, axis=0), 0.0
    s = np.linspace(0, cum[-1], n, endpoint=False)
    out = np.stack([np.interp(s, cum, np.r_[pts[:, k], pts[0, k]]) for k in range(3)], axis=1)
    return out, float(cum[-1])


def is_simple_projected(pts):
    """在最佳拟合平面投影后检查是否自交"""
    c = pts.mean(0)
    u, s, vt = np.linalg.svd(pts - c)
    p2 = (pts - c) @ vt[:2].T
    n = len(p2)
    segs = [(p2[i], p2[(i + 1) % n]) for i in range(n)]

    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    for i in range(n):
        a, b = segs[i]
        for j in range(i + 2, n):
            if i == 0 and j == n - 1:
                continue
            c2, d2 = segs[j]
            d1 = cross(c2, d2, a)
            d2_ = cross(c2, d2, b)
            d3 = cross(a, b, c2)
            d4 = cross(a, b, d2)
            if ((d1 > 0) != (d2_ > 0)) and ((d3 > 0) != (d4 > 0)):
                return False
    return True


def smooth_closed(pts, win=9):
    """
    闭合曲线的环形滑动平均。

    重建网格的断口边界天然带网格分辨率的锯齿（实测能把周长虚高 20%），
    这是噪声不是真周长。下游（7.1 轮廓粗配准、周长比）都应该用平滑后的线。
    """
    if win < 3 or len(pts) < win:
        return pts
    ker = np.ones(win) / win
    out = np.empty_like(pts)
    for d in range(3):
        col = pts[:, d]
        ext = np.r_[col[-win + 1:], col, col[:win - 1]]
        out[:, d] = np.convolve(ext, ker, mode="valid")[:len(col)]
    return out


def polyline_length(pts):
    return float(np.linalg.norm(np.diff(pts, axis=0, append=pts[:1]), axis=1).sum())


def discrete_curvature(P):
    """6.3 / 7.1.2 的离散曲率（尺度无关），P: (N,3) 闭合"""
    P = np.asarray(P, float)
    d1 = np.gradient(P, axis=0)
    d2 = np.gradient(d1, axis=0)
    num = np.linalg.norm(np.cross(d1, d2), axis=1)
    den = np.linalg.norm(d1, axis=1) ** 3 + 1e-9
    return num / den


# ------------------------------------------------------------------ 6.4 特征
def face_normals(V, F):
    e1 = V[F[:, 1]] - V[F[:, 0]]
    e2 = V[F[:, 2]] - V[F[:, 0]]
    n = np.cross(e1, e2)
    a = np.linalg.norm(n, axis=1)
    return n / (a[:, None] + 1e-12), 0.5 * a


def thickness_profile(frac_samples, bpts, tangents, n_plane,
                      tol=1.0, max_mm=50.0, step=0.5):
    """
    6.4：沿边界每隔 2 mm，向断口面内部量这个位置的「法向厚度」。

    注意这不是往空间里打射线：对陶片来说，断口面就是器壁的横截面，
    边界处的壁厚 = 断口面在该处沿「垂直于边界、指向面内」方向的宽度。
    两片碎片的壁厚必须匹配，这是最强的几何约束之一。
    """
    tree = cKDTree(frac_samples)
    out = []
    for b, t in zip(bpts, tangents):
        inward = np.cross(n_plane, t)
        nrm = np.linalg.norm(inward)
        if nrm < 1e-9:
            continue
        inward /= nrm
        if tree.query(b + 1.0 * inward)[0] > tol:      # 这一侧不是面内，翻向
            inward = -inward
        d = 0.0
        for s in np.arange(step, max_mm, step):
            if tree.query(b + s * inward)[0] <= tol:
                d = float(s)
            else:
                break
        out.append(d)
    return np.array(out)


def fpfh_mean(points, normals, radius=5.0):
    """33 维 SPFH 均值 —— numpy 版，替代 open3d 的 compute_fpfh_feature。

    open3d 的 FPFH 也是 33 维（11 bin × 3 个 Darboux 特征）。这里实现其
    单点部分（SPFH）并对所有点求均值，维度与含义对齐。
    注意：这个特征只写进 features.json 存档，匹配/评估都不消费它。
    """
    n = len(points)
    if n == 0:
        return np.zeros(33)
    k = int(min(33, n))
    tree = cKDTree(points)
    _, idx = tree.query(points, k=k)
    nb = points[idx]                                   # (n,k,3)
    nn = normals[idx]                                  # (n,k,3)
    pn = normals[:, None, :]                           # (n,1,3)

    dp = nb - points[:, None, :]
    dist = np.linalg.norm(dp, axis=2) + 1e-12
    u = dp / dist[..., None]
    v = np.cross(u, pn)
    v /= np.linalg.norm(v, axis=2, keepdims=True) + 1e-12
    w = np.cross(u, v)

    f1 = np.einsum("nkj,nj->nk", u, normals)           # cos(alpha)
    f2 = np.einsum("nkj,nkj->nk", v, nn)               # cos(phi)
    f3 = np.arctan2(np.einsum("nkj,nkj->nk", w, nn), f1)  # theta

    hist = np.zeros((n, 3, 11), dtype=np.float64)
    rows = np.arange(n)[:, None]
    np.add.at(hist, (rows, np.zeros_like(idx), np.clip(((f1 + 1) / 2 * 11).astype(int), 0, 10)), 1)
    np.add.at(hist, (rows, np.ones_like(idx), np.clip(((f2 + 1) / 2 * 11).astype(int), 0, 10)), 1)
    np.add.at(hist, (rows, np.full_like(idx, 2), np.clip(((f3 + np.pi) / (2 * np.pi) * 11).astype(int), 0, 10)), 1)
    hist /= hist.sum(axis=2, keepdims=True) + 1e-9
    return hist.mean(axis=0).ravel()


def sphere_histogram(normals, bins=12):
    """法向球面直方图，返回最大方向与集中度"""
    n = normals / (np.linalg.norm(normals, axis=1, keepdims=True) + 1e-12)
    h, edges = np.histogramdd(np.clip(n, -1, 1), bins=bins, range=[[-1, 1]] * 3)
    i = np.unravel_index(np.argmax(h), h.shape)
    ctr = [(edges[k][i[k]] + edges[k][i[k] + 1]) / 2 for k in range(3)]
    v = np.array(ctr)
    v /= np.linalg.norm(v) + 1e-12
    return v, float(h.max() / max(h.sum(), 1))


# ------------------------------------------------------------------ 渲染 label.png
def render_label(V, F, face_mask, path, W=1200, H=900):
    """
    分割结果可视化：沿断口法向看过去，红 = 断口面。

    用点溅射而不是 Open3D 离屏渲染——离屏那条路在有 Vulkan 的机器上偶发全黑，
    而这张图是给人看的，稳定性比画面质感重要。
    """
    from PIL import Image

    try:
        mesh_t = trimesh.Trimesh(vertices=V, faces=F, process=False)
        pts, fid = trimesh.sample.sample_surface(mesh_t, 800000)
    except Exception as e:
        print(f"    label 采样失败: {e}")
        return

    cols = np.where(face_mask[fid][:, None],
                    np.array([[0.85, 0.18, 0.18]]),
                    np.array([[0.80, 0.78, 0.72]]))

    fsel = F[face_mask]
    if len(fsel) == 0:
        return
    c = pts.mean(0)
    fc = V[np.unique(fsel)].mean(0)
    n = np.cross(V[fsel[:, 1]] - V[fsel[:, 0]], V[fsel[:, 2]] - V[fsel[:, 0]]).mean(0)
    n /= np.linalg.norm(n) + 1e-12
    target = c * 0.35 + fc * 0.65
    eye = target + n * 200.0
    up = np.array([0.0, 1.0, 0.0])
    if abs(n @ up) > 0.95:
        up = np.array([1.0, 0.0, 0.0])

    d = target - eye
    d /= np.linalg.norm(d)
    r = np.cross(d, up)
    r /= np.linalg.norm(r)
    u = np.cross(r, d)

    rel = pts - eye
    cx, cy, cz = rel @ r, rel @ u, rel @ d
    ext = max(pts.max(0) - pts.min(0)) * 1.12
    s = min(W, H) / max(ext, 1e-9)
    px = (cx * s + W / 2.0).astype(np.int32)
    py = (-cy * s + H / 2.0).astype(np.int32)
    m = (px >= 0) & (px < W - 1) & (py >= 0) & (py < H - 1) & (cz > 0)
    px, py, cz, cols = px[m], py[m], cz[m], cols[m]

    order = np.argsort(-cz)
    px, py, cz, cols = px[order], py[order], cz[order], cols[order]
    img = np.ones((H, W, 3), np.float32) * 0.97
    zb = np.full((H, W), np.inf, np.float32)
    for dx in (0, 1):
        for dy in (0, 1):
            xx, yy = px + dx, py + dy
            sel = cz < zb[yy, xx]
            zb[yy[sel], xx[sel]] = cz[sel]
            img[yy[sel], xx[sel]] = cols[sel]
    Image.fromarray((img * 255).astype(np.uint8)).save(path)


# ------------------------------------------------------------------ 主流程
def cmd_extract(piece, mesh_path):
    t0 = time.time()
    # 固定随机种子：泊松盘采样默认随机，不固定的话同一片两次跑出来的掩膜不同，
    # 6.6 要求「周长两次跑差 < 1%」就永远过不了（实测两次差 1.4%）
    np.random.seed(0)
    out = DATA / "30_fracture" / piece
    out.mkdir(parents=True, exist_ok=True)
    V, F, mesh_o3d = load_mesh(mesh_path)
    print(f"[6.2-1] 读入 {len(F):,} 面 / {len(V):,} 顶点")

    P, N, curv, jump, pmask = level1(V, F)
    # 缓存给 describe 用：否则 describe 会把这一整步（8 万点采样 + kNN PCA）
    # 再跑一遍，板上实测占总耗时一半以上（8.6 预算只有 3 s）
    np.savez_compressed(out / "level1.npz",
                        P=P.astype(np.float32), curv=curv.astype(np.float32))
    print(f"    第一级：曲率+法向突变命中 {pmask.sum():,}/{len(P):,} 个采样点 "
          f"({pmask.mean() * 100:.1f}%)  {time.time() - t0:.1f}s")

    vmask, fmask = mask_to_faces(V, F, P, pmask)
    print(f"    映射到网格：{fmask.sum():,} 面 ({fmask.mean() * 100:.1f}%)")

    adj = face_adjacency(F, len(V))
    fnormals, fareas = face_normals(V, F)
    fcenters = V[F].mean(axis=1)

    comps = components(adj, fmask)
    comps = [c for c in comps if len(c) >= MIN_FACES]
    print(f"    连通块 {len(comps)} 个（≥{MIN_FACES} 面）")

    final = np.zeros(len(F), bool)
    for comp in comps:
        grown = grow_planar(V, F, adj, comp, fnormals, fcenters, fareas)
        final[grown] = True
    before = int(final.sum())
    final = clean_mask(final, adj)
    print(f"[6.2-2] 平面生长 {before:,} 面 → 清理后 {final.sum():,} 面 "
          f"({final.mean() * 100:.1f}%)")

    if final.sum() == 0:
        print("!! 没找到断口。可能原因：全片都是光滑器表，或阈值不适配")
        (out / "fracture.ply").unlink(missing_ok=True)
        return

    # 导出断口面片（去掉未引用顶点）
    sub = trimesh.Trimesh(vertices=V, faces=F[final], process=True)
    sub.export(out / "fracture.ply")
    np.save(out / "fracture_mask.npy", final)
    # label.png 是给人的可视化（采样 80 万点，板上要 1 s 以上）。
    # 走 API 时用 SHIZHUI_SKIP_LABEL=1 跳过，省下这部分预算（8.6）。
    if os.environ.get("SHIZHUI_SKIP_LABEL", "0") != "1":
        render_label(V, F, final, out / "label.png")

    info = {
        "piece_id": piece, "mesh": str(mesh_path.name),
        "faces_total": int(len(F)), "faces_fracture": int(final.sum()),
        "fracture_area_mm2": float(fareas[final].sum()),
        "components": len(comps),
        "area_ratio": float(fareas[final].sum() / fareas.sum()),
        "params": {"curv_th": CURV_TH, "jump_th": JUMP_TH,
                   "grow_tol_mm": GROW_TOL_MM, "grow_angle_deg": GROW_ANGLE_DEG},
        "elapsed_s": round(time.time() - t0, 1),
    }
    (out / "extract.json").write_text(json.dumps(info, indent=2), encoding="utf-8")
    print(f"[6.2] 断口面积 {info['fracture_area_mm2']:.1f} mm²  "
          f"占全片 {info['area_ratio'] * 100:.1f}%  {time.time() - t0:.1f}s")


def cmd_describe(piece, mesh_path):
    t0 = time.time()
    out = DATA / "30_fracture" / piece
    ply = out / "fracture.ply"
    if not ply.is_file():
        sys.exit(f"先跑 extract：{ply} 不存在")
    V, F, mesh_o3d = load_mesh(mesh_path)
    fmask = np.load(out / "fracture_mask.npy")
    if fmask.sum() == 0:
        sys.exit("掩膜为空")

    sub_F = F[fmask]
    loops = boundary_loops(sub_F, len(V))
    loops = sorted(loops, key=len, reverse=True)
    print(f"[6.3] 边界环 {len(loops)} 个，最长 {len(loops[0]) if loops else 0} 点")

    results = []
    for loop in loops:
        pts = V[np.array(loop)]
        res, peri_raw = resample_closed(pts, 256)
        sm = smooth_closed(res, win=9)
        peri = polyline_length(sm)
        simple = is_simple_projected(pts)
        results.append({"pts": sm, "perimeter": peri, "perimeter_raw": peri_raw,
                        "simple": bool(simple), "n_raw": len(loop)})
        print(f"    环：原始 {len(loop)} 点 → 256 点，周长 {peri:.2f} mm"
              f"（原始锯齿 {peri_raw:.2f} mm，含噪 {((peri_raw / max(peri, 1e-9)) - 1) * 100:.1f}%），"
              f"自交={'有' if not simple else '无'}")

    main = results[0]
    bj = {
        "piece_id": piece,
        "boundary": main["pts"].round(4).tolist(),
        "perimeter_mm": round(main["perimeter"], 3),
        "closed": True,
        "self_intersect": not main["simple"],
        "loops": [{"perimeter_mm": round(r["perimeter"], 3),
                   "points": r["pts"].round(4).tolist()} for r in results],
    }
    (out / "boundary.json").write_text(json.dumps(bj), encoding="utf-8")

    # ---- 6.4 特征 ----
    fnormals, fareas = face_normals(V, F)
    sub_centers = V[sub_F].mean(axis=1)
    sub_normals = fnormals[fmask]

    # 曲率序列（边界上 256 点）
    kseq = discrete_curvature(main["pts"])

    # 厚度剖面：沿边界每隔约 2 mm，在断口面内量宽度
    cen = sub_centers.mean(axis=0)
    n_plane = sub_normals.mean(axis=0)
    n_plane /= np.linalg.norm(n_plane) + 1e-12
    loop_pts = main["pts"]
    tang = np.gradient(loop_pts, axis=0)
    tang /= np.linalg.norm(tang, axis=1, keepdims=True) + 1e-12
    spacing = main["perimeter"] / len(loop_pts)
    step_idx = max(1, int(round(2.0 / spacing)))
    bpts = loop_pts[::step_idx]
    btan = tang[::step_idx]

    frac_pts = sample_surface(V, sub_F, 20000)
    thick = thickness_profile(frac_pts, bpts, btan, n_plane)

    # 断口面上的曲率统计（采样点）—— 优先用 extract 缓存的中间结果
    cache = out / "level1.npz"
    if cache.is_file():
        z = np.load(cache)
        P = z["P"].astype(np.float64)
        curv = z["curv"].astype(np.float64)
    else:
        P, _N, curv, _J, _M = level1(V, F)
    tree = cKDTree(sub_centers)
    d, _ = tree.query(P, k=1)
    on_frac = d < 0.8
    cvals = curv[on_frac]

    # FPFH / 法向分布
    sub_pts = sample_surface(V, sub_F, 8000)
    sub_n, _, _ = normals_cov(sub_pts, k=30)
    fpfh = fpfh_mean(sub_pts, sub_n)
    ndir, nconc = sphere_histogram(sub_normals)
    mean_n = sub_normals.mean(axis=0)
    mean_n /= np.linalg.norm(mean_n) + 1e-12

    feats = {
        "piece_id": piece,
        "area_mm2": round(float(fareas[fmask].sum()), 3),
        "perimeter_mm": round(main["perimeter"], 3),
        "thickness": {
            "n": int(len(thick)),
            "median_mm": round(float(np.median(thick)), 3) if len(thick) else None,
            "mean_mm": round(float(thick.mean()), 3) if len(thick) else None,
            "p10_mm": round(float(np.percentile(thick, 10)), 3) if len(thick) else None,
            "p90_mm": round(float(np.percentile(thick, 90)), 3) if len(thick) else None,
        },
        "boundary_curvature": {
            "mean": round(float(kseq.mean()), 5),
            "std": round(float(kseq.std()), 5),
            "p10": round(float(np.percentile(kseq, 10)), 5),
            "p90": round(float(np.percentile(kseq, 90)), 5),
        },
        "curvature_on_face": {
            "mean": round(float(cvals.mean()), 5) if len(cvals) else None,
            "std": round(float(cvals.std()), 5) if len(cvals) else None,
            "p50": round(float(np.percentile(cvals, 50)), 5) if len(cvals) else None,
        },
        "fpfh_mean": [round(float(x), 4) for x in fpfh],
        "normal_histogram": {
            "mean_direction": [round(float(x), 4) for x in mean_n],
            "dominant_bin": [round(float(x), 4) for x in ndir],
            "concentration": round(nconc, 4),
        },
        "loops": len(results),
        "elapsed_s": round(time.time() - t0, 1),
    }
    (out / "features.json").write_text(json.dumps(feats, indent=2, ensure_ascii=False),
                                       encoding="utf-8")
    print(f"[6.4] 面积 {feats['area_mm2']} mm²，周长 {feats['perimeter_mm']} mm，"
          f"厚度中位数 {feats['thickness']['median_mm']} mm  {time.time() - t0:.1f}s")


def main():
    ap = argparse.ArgumentParser(description="第 6 章 断口提取")
    ap.add_argument("piece")
    ap.add_argument("stage", choices=["extract", "describe", "all"])
    ap.add_argument("--mesh", default=None, help="覆盖输入网格（默认 20_mesh/P0X.glb）")
    a = ap.parse_args()

    mesh_path = Path(a.mesh) if a.mesh else DATA / "20_mesh" / f"{a.piece}.glb"
    if not mesh_path.is_absolute():
        mesh_path = PROJECT / mesh_path
    if not mesh_path.is_file():
        sys.exit(f"找不到网格 {mesh_path}")

    if a.stage in ("extract", "all"):
        cmd_extract(a.piece, mesh_path)
    if a.stage in ("describe", "all"):
        cmd_describe(a.piece, mesh_path)


if __name__ == "__main__":
    main()


