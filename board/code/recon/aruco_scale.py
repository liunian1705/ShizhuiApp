#!/usr/bin/env python
"""
5.3 尺度：从 ArUco 解 mm/单位。

比指南原版放宽了三处，采集端少一大堆麻烦：
  1) 不要求「至少 3 个标记在 ≥60% 帧里被检出」，**任意一张标记只要在 ≥2 帧里出现**就能用
  2) 四个角不用一直露着 —— 每张标记各自独立求解，然后取中位数
  3) 卡可以歪、可以偏、可以被挡一部分，只要有两帧能看见同一张

用法:
  python aruco_scale.py P03
  python aruco_scale.py P03 --self-test
"""
import argparse
import os
import json
import sys
from itertools import combinations
from pathlib import Path

import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import colmap_io

PROJECT = Path(__file__).resolve().parents[2]
DATA = Path(os.environ.get("SHIZHUI_DATA_DIR", str(PROJECT / "data")))
MARKER_MM = 40.0           # 基准卡上 ArUco 边长（4.1）
MIN_PARALLAX_DEG = 1.5     # 两视图夹角太小则三角化退化
MIN_REPROJ_PX = 3.0        # 三角化后重投影误差上限


def detect_markers(img_path: Path):
    img = cv2.imread(str(img_path))
    if img is None:
        return {}
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    det = cv2.aruco.ArucoDetector(
        cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_4X4_50),
        cv2.aruco.DetectorParameters())
    corners, ids, _ = det.detectMarkers(gray)
    out = {}
    if ids is not None:
        for cid, c in zip(ids.ravel(), corners):
            out[int(cid)] = c.reshape(4, 2).astype(np.float64)
    return out


def K3_from(K4):
    """read_cameras 给的是 [fx,fy,cx,cy]，这里补成 3x3。"""
    fx, fy, cx, cy = K4
    return np.array([[fx, 0.0, cx], [0.0, fy, cy], [0.0, 0.0, 1.0]])


def proj_matrix(K4, R, t):
    return K3_from(K4) @ np.hstack([R, t[:, None]])


def triangulate(obs):
    """obs: [(P 3x4, uv 2)] 的两视图 DLT"""
    A = []
    for P, uv in obs:
        A.append(uv[0] * P[2] - P[0])
        A.append(uv[1] * P[2] - P[1])
    _, _, vt = np.linalg.svd(np.array(A))
    X = vt[-1]
    if abs(X[3]) < 1e-12:
        return None
    return X[:3] / X[3]


def reproj_error(P, X, uv):
    p = P @ np.r_[X, 1.0]
    if p[2] <= 1e-9:
        return 1e9
    return float(np.linalg.norm(p[:2] / p[2] - uv))


def estimate(observations, images, cams, marker_mm=MARKER_MM, verbose=True):
    """
    observations: {marker_id: [(image_name, corners 4x2)]}
    返回 scale(mm/unit) 与诊断信息
    """
    by_name = {im["name"]: im for im in images}
    per_marker, skipped = {}, []

    for mid, obs_list in observations.items():
        obs_list = [(n, c) for n, c in obs_list if n in by_name]
        if len(obs_list) < 2:
            skipped.append({"marker": mid, "reason": "只出现在 %d 帧" % len(obs_list)})
            continue
        scales = []
        for (n1, c1), (n2, c2) in combinations(obs_list, 2):
            im1, im2 = by_name[n1], by_name[n2]
            _, K1 = cams[im1["cam"]]
            _, K2 = cams[im2["cam"]]
            P1 = proj_matrix(K1, im1["R"], im1["t"])
            P2 = proj_matrix(K2, im2["R"], im2["t"])
            # 视差：两条视线的夹角
            X0 = triangulate([(P1, c1[0]), (P2, c2[0])])
            if X0 is None:
                continue
            o1 = -im1["R"].T @ im1["t"]
            o2 = -im2["R"].T @ im2["t"]
            v1 = X0 - o1
            v2 = X0 - o2
            ang = np.degrees(np.arccos(np.clip(
                v1 @ v2 / (np.linalg.norm(v1) * np.linalg.norm(v2) + 1e-12), -1, 1)))
            if ang < MIN_PARALLAX_DEG:
                continue
            Xs, errs, ok = [], [], True
            for k in range(4):
                X = triangulate([(P1, c1[k]), (P2, c2[k])])
                if X is None:
                    ok = False
                    break
                e = max(reproj_error(P1, X, c1[k]), reproj_error(P2, X, c2[k]))
                Xs.append(X)
                errs.append(e)
            if not ok or max(errs) > MIN_REPROJ_PX:
                continue
            Xs = np.array(Xs)
            edges = [np.linalg.norm(Xs[a] - Xs[b]) for a, b in ((0, 1), (1, 2), (2, 3), (3, 0))]
            if min(edges) <= 1e-9:
                continue
            scales.append({"scale": marker_mm / float(np.mean(edges)),
                           "pair": [n1, n2], "parallax_deg": round(float(ang), 2),
                           "reproj_px": round(float(max(errs)), 3)})
        if scales:
            s = np.array([x["scale"] for x in scales])
            per_marker[mid] = {
                "n_pairs": len(scales),
                "scale": float(np.median(s)),
                "spread": float(np.std(s) / (np.median(s) + 1e-12)),
                "pairs": scales,
            }
        else:
            skipped.append({"marker": mid, "reason": "所有视图对都退化或重投影超限"})

    if not per_marker:
        return None, {"per_marker": {}, "skipped": skipped}

    all_scales = np.array([v["scale"] for v in per_marker.values()])
    scale = float(np.median(all_scales))
    res = {
        "scale_mm_per_unit": round(scale, 6),
        "n_markers": len(per_marker),
        "n_pairs": int(sum(v["n_pairs"] for v in per_marker.values())),
        "spread": round(float(np.std(all_scales) / (scale + 1e-12)), 5),
        "per_marker": per_marker,
        "skipped": skipped,
    }
    if verbose:
        print(f"[5.3] 用了 {res['n_markers']} 个标记 / {res['n_pairs']} 对视图")
        print(f"    scale = {scale:.5f} mm/单位   spread = {res['spread'] * 100:.2f}%")
        for mid, v in per_marker.items():
            print(f"    标记 {mid}: {v['n_pairs']} 对，scale {v['scale']:.5f}，"
                  f"离散 {v['spread'] * 100:.2f}%")
        for s in skipped:
            print(f"    跳过 标记 {s['marker']}: {s['reason']}")
        if res["spread"] > 0.02:
            print("    !! spread > 2%（5.4 红线 3）：检查卡是否被打折打印、"
                  "或三角化是否退化")
    return scale, res


def self_test() -> bool:
    """用已知位姿合成观测，检查能不能把 1.0 解回来"""
    K = np.array([1000.0, 1000.0, 500.0, 500.0])
    # 40mm 的方块放在原点平面上，相机绕 y 轴摆三个位置看它
    corners3d = np.array([[-20, -20, 0], [20, -20, 0], [20, 20, 0], [-20, 20, 0]], float)
    cams, images, obs = {}, [], {}
    for i, deg in enumerate((-12.0, 0.0, 12.0)):
        a = np.radians(deg)
        C = np.array([200 * np.sin(a), 0.0, 200 * np.cos(a)])
        z = -C / np.linalg.norm(C)
        x = np.cross([0, 1, 0], z)
        x /= np.linalg.norm(x)
        y = np.cross(z, x)
        R = np.stack([x, y, z])
        t = -R @ C
        cams[1] = ("OPENCV", K)
        name = f"f{i}.jpg"
        images.append({"name": name, "cam": 1, "R": R, "t": t})
        P = proj_matrix(K, R, t)
        uv = []
        for X in corners3d:
            p = P @ np.r_[X, 1.0]
            uv.append(p[:2] / p[2])
        obs.setdefault(7, []).append((name, np.array(uv)))

    scale, res = estimate(obs, images, cams, verbose=False)
    ok = scale is not None and abs(scale - 1.0) < 1e-3
    print(f"[self-test] 合成观测应解出 1.00000，实得 {scale:.5f} -> {'PASS' if ok else 'FAIL'}")
    return ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("piece", nargs="?")
    ap.add_argument("--images", default=None)
    ap.add_argument("--model", default=None)
    ap.add_argument("--marker-mm", type=float, default=MARKER_MM)
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()

    if a.self_test:
        sys.exit(0 if self_test() else 1)
    if not a.piece:
        ap.error("要么给片号，要么 --self-test")

    rec = DATA / "10_recon" / a.piece
    img_dir = Path(a.images) if a.images else (
        rec / "images" if (rec / "images").is_dir() else DATA / "00_raw" / a.piece)
    model = Path(a.model) if a.model else rec / "sparse" / "0"
    txt = colmap_io.ensure_txt(model)
    cams = colmap_io.read_cameras(txt / "cameras.txt")
    images = colmap_io.read_images(txt / "images.txt")

    observations = {}
    for p in sorted(img_dir.glob("*.jpg")):
        got = detect_markers(p)
        for mid, c in got.items():
            observations.setdefault(mid, []).append((p.name, c))
    print(f"[5.3] {len(images)} 帧已注册，{len(observations)} 个标记被检出")

    scale, res = estimate(observations, images, cams, marker_mm=a.marker_mm)
    if scale is None:
        print("!! 解不出尺度。原因通常是：卡没在 ≥2 帧里同时出现，或标记太小/太糊")
        rec.mkdir(parents=True, exist_ok=True)
        (rec / "scale.json").write_text(json.dumps(
            {"piece_id": a.piece, "ok": False, "detail": res}, indent=2, ensure_ascii=False),
            encoding="utf-8")
        sys.exit(2)

    res.update({"piece_id": a.piece, "ok": True, "marker_mm": a.marker_mm})
    (rec / "scale.json").write_text(json.dumps(res, indent=2, ensure_ascii=False), encoding="utf-8")
    print(f"    已写 {rec / 'scale.json'}")


if __name__ == "__main__":
    main()
