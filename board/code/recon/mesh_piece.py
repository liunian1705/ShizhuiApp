#!/usr/bin/env python
"""
5.5 网格化与轻量化。

与指南代码的两处差异（都写在方案文档里）：
  D-05 指南把 apply_scale 放在网格化之后，但 0.15 mm 体素 / 1.5 mm 邻域都是按毫米写的，
       所以这里先缩放、再网格化，导出时不再乘。
  D-06 原点用包围盒中心（2.2 规矩二），不是质心。

用法:
  python mesh_piece.py P00 --scale 42.86
  python mesh_piece.py P03 --auto-scale-from 120     # 仅合成数据用
"""
import argparse
import json
import os
import sys
import time
from pathlib import Path

import numpy as np
import open3d as o3d

PROJECT = Path(__file__).resolve().parents[2]
DATA = Path(os.environ.get("SHIZHUI_DATA_DIR", str(PROJECT / "data")))
VOXEL_MM = 0.15
NORMAL_RADIUS_MM = 1.5
POISSON_DEPTH = 9
POISSON_SCALE = 1.1
DENSITY_TRIM = 0.02
TARGET_FACES = 50000


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("piece")
    ap.add_argument("--scale", type=float, default=1.0, help="mm / 任意单位，来自 5.3 的 ArUco")
    ap.add_argument("--auto-scale-from", type=float, default=None,
                    help="仅合成数据：用已知真实最大尺寸反推 scale")
    a = ap.parse_args()

    rec = DATA / "10_recon" / a.piece
    out_mesh = DATA / "20_mesh"
    out_mesh.mkdir(parents=True, exist_ok=True)
    src = rec / f"{a.piece}_dense.ply"
    if not src.is_file():
        sys.exit(f"找不到 {src}")

    t0 = time.time()
    pcd = o3d.io.read_point_cloud(str(src))
    print(f"[1] 读入 {len(pcd.points):,} 点  {time.time() - t0:.1f}s")
    if len(pcd.points) == 0:
        sys.exit("点云为空")

    # ---- 尺度：先换算成毫米，后面所有参数才有物理意义（D-05）----
    pts = np.asarray(pcd.points)
    if a.auto_scale_from:
        ext = float((pts.max(0) - pts.min(0)).max())
        scale = a.auto_scale_from / ext
        print(f"    自动尺度 {scale:.3f} mm/unit（真实最大尺寸 {a.auto_scale_from} mm / 实测 {ext:.3f}）")
    else:
        scale = a.scale
    pcd.scale(scale, center=(0.0, 0.0, 0.0))

    # ---- 5.5 正文 ----
    t = time.time()
    pcd = pcd.voxel_down_sample(VOXEL_MM)
    print(f"[2] 体素 {VOXEL_MM} mm 降采样 -> {len(pcd.points):,} 点  {time.time() - t:.1f}s")

    t = time.time()
    pcd.estimate_normals(o3d.geometry.KDTreeSearchParamHybrid(
        radius=NORMAL_RADIUS_MM, max_nn=30))
    pcd.orient_normals_consistent_tangent_plane(20)
    print(f"[3] 法向估计 + 一致朝向  {time.time() - t:.1f}s")

    t = time.time()
    mesh, densities = o3d.geometry.TriangleMesh.create_from_point_cloud_poisson(
        pcd, depth=POISSON_DEPTH, scale=POISSON_SCALE)
    print(f"[4] 泊松 depth={POISSON_DEPTH} -> {len(mesh.triangles):,} 面  {time.time() - t:.1f}s")

    t = time.time()
    mesh.remove_vertices_by_mask(np.asarray(densities) < DENSITY_TRIM)
    mesh.remove_degenerate_triangles()
    mesh.remove_duplicated_vertices()
    print(f"[5] 密度裁剪 -> {len(mesh.triangles):,} 面  {time.time() - t:.1f}s")

    t = time.time()
    if len(mesh.triangles) > TARGET_FACES:
        mesh = mesh.simplify_quadric_decimation(TARGET_FACES)
    mesh.compute_vertex_normals()
    print(f"[6] 减面 -> {len(mesh.triangles):,} 面 / {len(mesh.vertices):,} 顶点  {time.time() - t:.1f}s")

    # 原点 = 包围盒中心（D-06）
    center = mesh.get_axis_aligned_bounding_box().get_center()
    mesh.translate(-center)

    ext = mesh.get_axis_aligned_bounding_box().get_extent()
    print(f"[7] 尺寸 {ext.round(2)} mm，包围盒中心归零")

    # D-09：中间 STL 留在 10_recon，20_mesh 只放定稿 glb
    stl_path = rec / f"{a.piece}_poisson.stl"
    o3d.io.write_triangle_mesh(str(stl_path), mesh)

    # GLB 用 trimesh 导（5.5 原文就是这么写的）。两个坑：
    #  - open3d 的 glTF 导出器写出的文件读不回来（Buffer view out of range），不能用，见 D-14
    #  - 必须显式 include_normals=True，否则 GLB 里没有顶点法向，App 端只能平面着色
    import trimesh
    m = trimesh.load(str(stl_path), force="mesh")
    m.merge_vertices()
    m.fix_normals()
    glb = out_mesh / f"{a.piece}.glb"
    glb.write_bytes(trimesh.exchange.gltf.export_glb(m, include_normals=True))

    size_mb = glb.stat().st_size / 1048576
    info = {
        "piece_id": a.piece, "scale_mm_per_unit": round(scale, 4),
        "points_in": int(len(pts)), "faces": int(len(m.faces)),
        "vertices": int(len(m.vertices)),
        "extent_mm": np.round(m.extents, 2).tolist(), "glb_mb": round(size_mb, 2),
        "glb_reader": "trimesh",
    }
    (rec / "mesh_info.json").write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"[8] 写盘 {glb}  {size_mb:.1f} MB  面数 {len(m.faces):,}")
    print(f"    合计 {time.time() - t0:.0f}s")


if __name__ == "__main__":
    main()
