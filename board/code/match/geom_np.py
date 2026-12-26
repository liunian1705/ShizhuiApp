#!/usr/bin/env python
"""
几何原语 —— 只用 numpy + scipy，不依赖 Open3D。

理由（8.3）：RK3588 上 aarch64 没有可用的 open3d wheel，所以第 7 章的配准
必须用 numpy + scipy 写一遍。这里就是那一遍：PC 和板子同一份代码。
"""
from pathlib import Path

import numpy as np
from scipy.spatial import cKDTree

TYPE = {"char": "i1", "uchar": "u1", "short": "i2", "ushort": "u2",
        "int": "i4", "uint": "u4", "float": "f4", "double": "f8"}


# ------------------------------------------------------------------ IO
def read_ply(path):
    """读 binary_little_endian PLY，返回 (xyz, normals 或 None, rgb 或 None)"""
    with open(path, "rb") as f:
        if f.readline().strip() != b"ply":
            raise ValueError(f"不是 PLY: {path}")
        n, fields = 0, []
        while True:
            line = f.readline().strip()
            if not line:
                continue
            p = line.split()
            if p[0] == b"element" and p[1] == b"vertex":
                n = int(p[2])
            elif p[0] == b"property" and p[1] != b"list":
                fields.append((p[-1].decode(), "<" + TYPE[p[1].decode()]))
            elif p[0] == b"end_header":
                break
        dt = np.dtype(fields)
        buf = np.frombuffer(f.read(n * dt.itemsize), dtype=dt, count=n)
    names = [f[0] for f in fields]
    xyz = np.stack([buf["x"], buf["y"], buf["z"]], 1).astype(np.float64)
    nrm = np.stack([buf["nx"], buf["ny"], buf["nz"]], 1).astype(np.float64) \
        if {"nx", "ny", "nz"} <= set(names) else None
    rgb = np.stack([buf["red"], buf["green"], buf["blue"]], 1) / 255.0 \
        if {"red", "green", "blue"} <= set(names) else None
    return xyz, nrm, rgb


def write_ply(path, xyz, normals=None, rgb=None):
    n = len(xyz)
    has_n, has_c = normals is not None, rgb is not None
    fields = [("x", "<f4"), ("y", "<f4"), ("z", "<f4")]
    if has_n:
        fields += [("nx", "<f4"), ("ny", "<f4"), ("nz", "<f4")]
    if has_c:
        fields += [("red", "u1"), ("green", "u1"), ("blue", "u1")]
    hdr = ["ply", "format binary_little_endian 1.0", f"element vertex {n}"]
    for name, t in fields:
        hdr.append(f"property {'uchar' if t == 'u1' else 'float'} {name}")
    hdr.append("end_header")
    rec = np.zeros(n, dtype=fields)
    rec["x"], rec["y"], rec["z"] = xyz[:, 0], xyz[:, 1], xyz[:, 2]
    if has_n:
        rec["nx"], rec["ny"], rec["nz"] = normals[:, 0], normals[:, 1], normals[:, 2]
    if has_c:
        c = np.clip(rgb * 255.0, 0, 255).astype(np.uint8)
        rec["red"], rec["green"], rec["blue"] = c[:, 0], c[:, 1], c[:, 2]
    with open(path, "wb") as f:
        f.write(("\n".join(hdr) + "\n").encode("ascii"))
        f.write(rec.tobytes())


def read_ply_full(path):
    """
    读 PLY 的顶点 + 面 + 法向。

    为什么需要面：fracture.ply 可能是粗三角化的（earcut 出来的圆盘只有几百个顶点），
    拿顶点当点云会让配准严重欠采样。按面积在面上采样，结果与网格细分程度无关。
    """
    with open(path, "rb") as f:
        if f.readline().strip() != b"ply":
            raise ValueError(f"不是 PLY: {path}")
        nv, nf = 0, 0
        vfields, fcount_type = [], "uchar"
        while True:
            line = f.readline().strip()
            if not line:
                continue
            p = line.split()
            if p[0] == b"element" and p[1] == b"vertex":
                nv = int(p[2])
            elif p[0] == b"element" and p[1] == b"face":
                nf = int(p[2])
            elif p[0] == b"property" and p[1] == b"list":
                fcount_type = p[2].decode()
            elif p[0] == b"property":
                vfields.append((p[-1].decode(), "<" + TYPE[p[1].decode()]))
            elif p[0] == b"end_header":
                break
        vdt = np.dtype(vfields)
        buf = np.frombuffer(f.read(nv * vdt.itemsize), dtype=vdt, count=nv)
        names = [x[0] for x in vfields]
        xyz = np.stack([buf["x"], buf["y"], buf["z"]], 1).astype(np.float64)
        nrm = np.stack([buf["nx"], buf["ny"], buf["nz"]], 1).astype(np.float64) \
            if {"nx", "ny", "nz"} <= set(names) else None
        faces = []
        if nf:
            cnt_dt = np.dtype("<" + TYPE[fcount_type])
            idx_dt = np.dtype("<i4")
            for _ in range(nf):
                k = int(np.frombuffer(f.read(cnt_dt.itemsize), cnt_dt)[0])
                faces.append(np.frombuffer(f.read(k * idx_dt.itemsize), idx_dt))
    return xyz, nrm, (np.stack(faces) if faces else None)


def sample_surface(xyz, faces, n_samples, rng_seed=0):
    """按面积在三角面上均匀采样（面积加权 + 重心坐标）"""
    if faces is None or len(faces) == 0:
        return xyz
    tri = xyz[faces]
    a = 0.5 * np.linalg.norm(np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0]), axis=1)
    if a.sum() <= 0:
        return xyz
    rng = np.random.default_rng(rng_seed)
    pick = rng.choice(len(faces), size=n_samples, p=a / a.sum())
    r1, r2 = rng.random((2, n_samples))
    s = np.sqrt(r1)
    w = np.stack([1 - s, s * (1 - r2), s * r2], axis=1)
    return np.einsum("nk,nkj->nj", w, tri[pick])


# ------------------------------------------------------------------ 基础算子
def voxel_down(xyz, voxel):
    """体素下采样：取整坐标做哈希（8.3 里给的板端方案）"""
    if voxel <= 0:
        return xyz
    key = np.floor(xyz / voxel).astype(np.int64)
    _, idx = np.unique(key, axis=0, return_index=True)
    return xyz[np.sort(idx)]


def estimate_normals(xyz, k=24, orient_to=None):
    """邻域协方差的最小特征向量（8.3：cKDTree + eigvalsh）"""
    k = min(k, len(xyz))
    tree = cKDTree(xyz)
    _, idx = tree.query(xyz, k=k)
    nb = xyz[idx]                                   # (N,k,3)
    nb = nb - nb.mean(axis=1, keepdims=True)
    cov = np.einsum("nki,nkj->nij", nb, nb) / k
    w, v = np.linalg.eigh(cov)
    n = v[:, :, 0]
    if orient_to is not None:
        flip = (n @ orient_to) < 0
        n[flip] *= -1
    return n


def kabsch(A, B):
    """求 T 使 B 变到 A（对应点一一对应）"""
    ca, cb = A.mean(0), B.mean(0)
    H = (B - cb).T @ (A - ca)
    U, S, Vt = np.linalg.svd(H)
    D = np.diag([1.0, 1.0, np.sign(np.linalg.det(Vt.T @ U.T))])
    R = Vt.T @ D @ U.T
    T = np.eye(4)
    T[:3, :3] = R
    T[:3, 3] = ca - R @ cb
    return T


def apply_T(T, xyz):
    return xyz @ T[:3, :3].T + T[:3, 3]


def rt_from_omega_t(omega, t):
    """小角度旋转向量 -> 4x4（Rodrigues）"""
    th = np.linalg.norm(omega)
    if th < 1e-12:
        R = np.eye(3)
    else:
        a = omega / th
        K = np.array([[0, -a[2], a[1]], [a[2], 0, -a[0]], [-a[1], a[0], 0]])
        R = np.eye(3) + np.sin(th) * K + (1 - np.cos(th)) * (K @ K)
    T = np.eye(4)
    T[:3, :3] = R
    T[:3, 3] = t
    return T


# ------------------------------------------------------------------ 配准
def icp_point_to_plane(src, tgt, tgt_n, T0=None, max_corr=3.0, iters=80, tol=1e-6):
    """
    point-to-plane ICP（7.1.3）。只用 numpy，板端可跑。
    返回 (T, 状态字典)
    """
    T = np.eye(4) if T0 is None else T0.copy()
    tree = cKDTree(tgt)
    prev = np.inf
    used = 0
    for it in range(iters):
        p = apply_T(T, src)
        d, idx = tree.query(p, k=1)
        m = d < max_corr
        if m.sum() < 12:
            return T, {"ok": False, "reason": "inliers<12", "iters": it, "inliers": int(m.sum())}
        p_in, q_in, n_in = p[m], tgt[idx[m]], tgt_n[idx[m]]
        r = np.einsum("ij,ij->i", p_in - q_in, n_in)
        # 法方程：min || A x + r ||，x = [omega, t]
        A = np.hstack([np.cross(p_in, n_in), n_in])
        x, *_ = np.linalg.lstsq(A, -r, rcond=None)
        dT = rt_from_omega_t(x[:3], x[3:])
        T = dT @ T
        rms = float(np.sqrt(np.mean(r ** 2)))
        used = int(m.sum())
        if abs(prev - rms) < tol:
            break
        prev = rms
    p = apply_T(T, src)
    d, idx = tree.query(p, k=1)
    m = d < max_corr
    rms = float(np.sqrt(np.mean(np.minimum(d[m], max_corr) ** 2))) if m.any() else float("inf")
    return T, {"ok": True, "iters": it + 1, "inliers": int(m.sum()), "rms": rms}


def signed_distance(src, tgt, tgt_n):
    """到目标面的有符号距离（8.3 的近似方案：最近点距离 + 法向定号）"""
    tree = cKDTree(tgt)
    d, idx = tree.query(src, k=1)
    sign = np.sign(np.einsum("ij,ij->i", src - tgt[idx], tgt_n[idx]))
    sign[sign == 0] = 1.0
    return d * sign, idx


# ------------------------------------------------------------------ 曲线
def resample_closed(pts, n=256):
    seg = np.linalg.norm(np.diff(pts, axis=0, append=pts[:1]), axis=1)
    cum = np.concatenate([[0.0], np.cumsum(seg)])
    if cum[-1] < 1e-9:
        return pts[:1].repeat(n, axis=0)
    s = np.linspace(0, cum[-1], n, endpoint=False)
    return np.stack([np.interp(s, cum, np.r_[pts[:, k], pts[0, k]]) for k in range(3)], axis=1)


def discrete_curvature(P):
    P = np.asarray(P, float)
    d1 = np.gradient(P, axis=0)
    d2 = np.gradient(d1, axis=0)
    return np.linalg.norm(np.cross(d1, d2), axis=1) / (np.linalg.norm(d1, axis=1) ** 3 + 1e-9)
