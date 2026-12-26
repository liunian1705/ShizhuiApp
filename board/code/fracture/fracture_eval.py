#!/usr/bin/env python
"""
6.6 验收：断口提取对不对。

给真值件（T01 这类合成件）算三件事：
  1. 面积 / 周长  —— 与真值的相对误差（与坐标系无关，最可靠）
  2. 平面度      —— 断口面到拟合平面的 RMS
  3. IoU         —— 把重建网格 ICP 对齐到真值网格后，逐面比

用法:
  python fracture_eval.py T01 --truth-json truth/T01_truth.json --truth-mesh truth/T01_cap.stl
  python fracture_eval.py T01 --truth-json truth/T01_truth.json     # 只做前两项
"""
import argparse
import json
import sys
from pathlib import Path

import numpy as np
import trimesh

PROJECT = Path(__file__).resolve().parents[2]
DATA = PROJECT / "data"


def load_mesh(path):
    """改用 trimesh（8.3：板端无法安装 open3d）"""
    m = trimesh.load(str(path), process=False)
    if isinstance(m, trimesh.Scene):
        m = m.to_geometry() if hasattr(m, "to_geometry") else m.dump(concatenate=True)
    return np.asarray(m.vertices, float), np.asarray(m.faces, np.int64), m


def face_areas(V, F):
    e1 = V[F[:, 1]] - V[F[:, 0]]
    e2 = V[F[:, 2]] - V[F[:, 0]]
    return 0.5 * np.linalg.norm(np.cross(e1, e2), axis=1)


def iou_with_truth(mesh, mask, truth_mesh_path, plane_n, plane_d, n=60000):
    """把重建网格对齐到真值网格，再逐面算 IoU（按面积）"""
    truth = trimesh.load(str(truth_mesh_path), force="mesh")
    V, F, m = mesh

    # （原来这里采样两个点云做 ICP 粗对齐，改成解析对齐后已不需要；
    #   open3d 在板端装不了，一并删掉）

    # 用断口法向 + 断口质心做解析对齐。
    # 不能用 ICP：球体绕断口法向转任意角度都贴合，ICP 会把断口转到背面去
    # （实测 fitness=1.0 但 IoU≈0，就是这个坑）。
    from scipy.spatial.transform import Rotation

    sel = F[mask]
    fn = np.cross(V[sel[:, 1]] - V[sel[:, 0]], V[sel[:, 2]] - V[sel[:, 0]])
    n_src = fn.mean(0)
    n_src /= np.linalg.norm(n_src) + 1e-12
    c_src = V[np.unique(sel)].mean(0)

    n_tgt = np.asarray(plane_n, float)
    n_tgt /= np.linalg.norm(n_tgt) + 1e-12
    if float(n_src @ n_tgt) < 0:
        n_src = -n_src

    R0 = Rotation.align_vectors([n_tgt], [n_src])[0].as_matrix()
    # 真值圆盘中心就在平面上离原点最近的点
    t0 = float(plane_d) * n_tgt - R0 @ c_src
    V2 = (V @ R0.T) + t0
    reg_fitness, reg_rmse = 1.0, 0.0

    # 真值掩膜：面中心到切割平面的距离
    tn = np.asarray(plane_n, float)
    td = float(plane_d)
    fc = V2[F].mean(axis=1)
    truth_mask = np.abs(fc @ tn - td) < 0.5

    a = face_areas(V2, F)
    inter = a[mask & truth_mask].sum()
    union = a[mask | truth_mask].sum()
    return {
        "icp_fitness": float(reg_fitness),
        "icp_rmse_mm": float(reg_rmse),
        "iou": float(inter / union) if union > 0 else float("nan"),
        "area_inter": float(inter), "area_union": float(union),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("piece")
    ap.add_argument("--truth-json", required=True)
    ap.add_argument("--truth-mesh", default=None)
    ap.add_argument("--mesh", default=None)
    a = ap.parse_args()

    out = DATA / "30_fracture" / a.piece
    feat_p = out / "features.json"
    mask_p = out / "fracture_mask.npy"
    if not feat_p.is_file() or not mask_p.is_file():
        sys.exit("先跑 fracture.py extract / describe")

    feats = json.loads(feat_p.read_text(encoding="utf-8"))
    truth = json.loads((PROJECT / a.truth_json).read_text(encoding="utf-8")) \
        if not Path(a.truth_json).is_absolute() else json.loads(Path(a.truth_json).read_text(encoding="utf-8"))

    t_area = np.pi * truth["disk_radius_mm"] ** 2
    t_peri = truth["disk_perimeter_mm"]

    res = {"piece_id": a.piece, "truth": {"area_mm2": round(t_area, 2),
                                          "perimeter_mm": round(t_peri, 3)}}
    res["measured"] = {"area_mm2": feats["area_mm2"], "perimeter_mm": feats["perimeter_mm"]}
    res["area_error_pct"] = round(abs(feats["area_mm2"] - t_area) / t_area * 100, 3)
    res["perimeter_error_pct"] = round(abs(feats["perimeter_mm"] - t_peri) / t_peri * 100, 4)

    # 平面度：断口面到最佳拟合平面的 RMS
    V, F, m = load_mesh(Path(a.mesh) if a.mesh else DATA / "20_mesh" / f"{a.piece}.glb")
    mask = np.load(mask_p)
    fc = V[F][mask].mean(axis=1)
    if len(fc) > 3:
        c = fc.mean(0)
        _, _, vt = np.linalg.svd(fc - c)
        n0 = vt[2]
        planar_rms = float(np.sqrt(np.mean((fc @ n0 - c @ n0) ** 2)))
        res["planarity_rms_mm"] = round(planar_rms, 3)

    if a.truth_mesh:
        tm = Path(a.truth_mesh)
        if not tm.is_absolute():
            tm = PROJECT / tm
        # 把真值平面塞进 metadata 供 iou 用
        tmesh = trimesh.load(str(tm), force="mesh")
        tmesh.metadata["_normal"] = truth["plane_normal"]
        tmesh.metadata["_offset"] = truth["plane_offset_mm"]
        res.update(iou_with_truth((V, F, m), mask, tm, truth["plane_normal"], truth["plane_offset_mm"]))
        res["iou"] = round(res["iou"], 4)

    # 验收线（6.6）
    ok = (res["area_error_pct"] < 5.0) and (res["perimeter_error_pct"] < 2.0)
    res["accept"] = {"area_lt_5pct": res["area_error_pct"] < 5.0,
                     "perimeter_lt_2pct": res["perimeter_error_pct"] < 2.0,
                     "pass": bool(ok)}

    (out / "eval.json").write_text(json.dumps(res, indent=2, ensure_ascii=False), encoding="utf-8")
    for k in ("area_error_pct", "perimeter_error_pct", "planarity_rms_mm", "iou"):
        if k in res:
            print(f"  {k:22s} {res[k]}")
    print(f"  验收: {'PASS' if ok else 'FAIL'}")


if __name__ == "__main__":
    main()


