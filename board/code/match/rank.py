#!/usr/bin/env python
"""
7.4 融合与排序 —— 产出 App 直接读的 candidates_PXX.json（格式见附录 B）。

三路证据：形（7.1）、纹（7.2，未做时返回 None）、文（7.3，选做）。
素面陶没有纹饰时，纹饰那一路的权重按比例转给形（7.4 原文）。

同时产出「配准剖面图」：沿断口法向切一刀，看两片的贴合情况。
这张图是答辩时最有说服力的一页（7.4 原文）。

用法：
  python rank.py T02A                 # 与库里其它所有片配对
  python rank.py T02A --topk 3
  python rank.py P03 --mode pair --candidate P07      # 方案 A：只比较指定两片
  python rank.py P03 --mode library --include P01,P03  # 方案 B：只在指定库内比较
"""
import argparse
import json
import os
import sys
import time
from datetime import datetime
from pathlib import Path

import numpy as np
try:
    from PIL import Image, ImageDraw
    HAVE_PIL = True
except Exception:            # 板端不装 Pillow 也能跑，只是不生成 section.png
    Image = ImageDraw = None
    HAVE_PIL = False

sys.path.insert(0, str(Path(__file__).resolve().parent))
import geom_np as G
import pattern_match as PM
import shape_match as SM

PROJECT = Path(__file__).resolve().parents[2]
DATA = Path(os.environ.get("SHIZHUI_DATA_DIR", str(PROJECT / "data")))

W_SHAPE, W_PATTERN, W_TEXT = 0.65, 0.30, 0.05     # 7.4 的经验值，真值集上要重搜
SLICE_MM = 0.6                                     # 剖面图切片厚度


def library(exclude=None, include=None, candidate=None):
    """列出可参与匹配的碎片。

    candidate: 方案 A 只比对指定的一片；
    include:   方案 B 只比对给定库内的片号列表（None 表示不限制）。
    """
    allowed = None
    if candidate:
        allowed = {candidate}
    elif include is not None:
        allowed = set(include)
    out = []
    for d in sorted((DATA / "30_fracture").glob("*")):
        if d.is_dir() and (d / "fracture.ply").is_file() and d.name != exclude:
            if allowed is not None and d.name not in allowed:
                continue
            out.append(d.name)
    return out


def fuse(s_shape, s_pattern, s_text):
    """三路融合；缺项按比例转移权重（7.4 的代码块）"""
    w_s, w_p, w_t = W_SHAPE, W_PATTERN, W_TEXT
    if s_pattern is None and s_text is None:
        return float(np.clip(s_shape, 0, 1))
    if s_pattern is None:
        w_s, w_p = w_s + w_p, 0.0
    if s_text is None:
        w_s, w_t = w_s + w_t, 0.0
    total = w_s + w_p + w_t
    return float((w_s * s_shape + w_p * (s_pattern or 0.0) + w_t * (s_text or 0.0)) / total)


def section_image(A, B, T, path, width_mm=120.0, px_per_mm=5.0, w_mm=1.2):
    """
    配准剖面图：把两片投到断口平面上，取 v≈0 的一条薄片，画 (u, w) 剖面。
    w 是沿断口法向的坐标 —— 能一眼看出「咬合」还是「贴在一起」。
    """
    pA = G.apply_T(T, A["xyz"])
    pB = B["xyz"]
    c = pB.mean(axis=0)
    _, n = SM._fit_plane(pB)
    e1 = np.cross(n, [0.0, 1.0, 0.0])
    if np.linalg.norm(e1) < 1e-6:
        e1 = np.cross(n, [1.0, 0.0, 0.0])
    e1 /= np.linalg.norm(e1)
    e2 = np.cross(n, e1)

    def proj(p):
        q = p - c
        return np.stack([q @ e1, q @ e2, q @ n], axis=1)

    qa, qb = proj(pA), proj(pB)
    W = int(width_mm * px_per_mm)
    PXW = 40.0                       # 纵向放大：让亚毫米的缝看得见
    H = int(2 * w_mm * PXW)
    img = Image.new("RGB", (W, H), (250, 250, 248))
    d = ImageDraw.Draw(img)
    mid_w = H / 2
    d.line([0, mid_w, W, mid_w], fill=(225, 225, 225), width=1)

    def put(q, col, sel):
        u = (q[sel, 0] / width_mm + 0.5) * W
        w = mid_w - q[sel, 2] * PXW
        for x, y in zip(u, w):
            if 0 <= x < W and 0 <= y < H:
                d.point((int(x), int(y)), fill=col)

    put(qb, (40, 90, 200), np.abs(qb[:, 1]) < SLICE_MM)
    put(qa, (200, 60, 60), np.abs(qa[:, 1]) < SLICE_MM)
    d.text((6, 3), "section along fracture normal  (red=A after T, blue=B)", fill=(90, 90, 90))
    d.text((6, H - 12), f"u [mm]   w: +/-{w_mm} mm", fill=(90, 90, 90))
    img.save(path)


def make_pair_glb(piece, other, T, out_dir):
    """把 B 保持原位、A 经 T 变换后合并，导出候选拼合 GLB（供 App / 电脑大屏显示）。"""
    try:
        import trimesh
        ma_path = DATA / "20_mesh" / f"{piece}.glb"
        mb_path = DATA / "20_mesh" / f"{other}.glb"
        if not ma_path.is_file() or not mb_path.is_file():
            return None
        ma = trimesh.load(str(ma_path), force="mesh")
        mb = trimesh.load(str(mb_path), force="mesh")
        if ma is None or mb is None or len(getattr(ma, "vertices", [])) == 0 or len(getattr(mb, "vertices", [])) == 0:
            return None
        ma = ma.copy()
        ma.apply_transform(np.asarray(T, dtype=float))
        pair = trimesh.util.concatenate([ma, mb])
        pair.export(out_dir / "pair.glb")
        return f"40_match/{piece}-{other}/pair.glb"
    except Exception:
        return None


def rank(piece, topk=3, verbose=True, mode="single", candidate=None,
         include=None, library_id=""):
    t0 = time.time()
    lib = library(exclude=piece, include=include, candidate=candidate)
    if not lib:
        raise SystemExit("没有可参与匹配的碎片（检查 mode/candidate/include 与 30_fracture 数据）")
    A = SM.load_fracture(piece)
    _, nA = SM._fit_plane(A["xyz"])
    band_a = PM.extract_band(piece, A["bnd"], nA)     # 没有彩色点云 -> None
    rows = []
    for other in lib:
        B = SM.load_fracture(other)
        r, T = SM.match_pair(A, B, verbose=verbose)
        _, nB = SM._fit_plane(B["xyz"])
        band_b = PM.extract_band(other, B["bnd"], nB)
        s_pattern, pdetail = PM.pattern_score(band_a, band_b, np.array(r["T"]), A["bnd"])
        s_text = None
        score = fuse(r["score"], s_pattern, s_text)
        out_dir = DATA / "40_match" / f"{piece}-{other}"
        out_dir.mkdir(parents=True, exist_ok=True)
        np.save(out_dir / "T.npy", np.array(r["T"]))
        if HAVE_PIL:
            section_image(A, B, np.array(r["T"]), out_dir / "section.png")
        pair_glb = make_pair_glb(piece, other, np.array(r["T"]), out_dir)
        rows.append({
            "piece_id": other,
            "score": round(score, 4),
            "score_raw": round(float(r.get("score_raw", r["score"])), 4),
            "shape": r["score"],
            "pattern": None if s_pattern is None else round(s_pattern, 4),
            "pattern_detail": pdetail,
            "text": s_text,
            "rmse_mm": r["rmse_mm"],
            "contact_ratio": r["fit_ratio"],
            "boundary_contact": r["boundary_contact"],
            "penetration": r["penetration"],
            "normal_deg": r["normal_median_deg"],
            "ambiguous": r["ambiguous"],
            "accepted": r["accepted"],
            "section_img": (f"40_match/{piece}-{other}/section.png"
                            if HAVE_PIL else None),
            "pair_glb": pair_glb,
            "T": np.asarray(r["T"], dtype=float).round(6).tolist(),
        })

    rows.sort(key=lambda x: x["score"], reverse=True)
    for i, r in enumerate(rows, 1):
        r["rank"] = i
    doc = {
        "piece_id": piece,
        "mode": mode,
        "library_id": library_id or "",
        "generated_at": datetime.now().astimezone().isoformat(timespec="seconds"),
        "elapsed_ms": int((time.time() - t0) * 1000),
        "weights": {"shape": W_SHAPE, "pattern": W_PATTERN, "text": W_TEXT},
        "candidates": rows[:topk],
        "all_pairs": rows,
    }
    out = DATA / "50_out"
    out.mkdir(parents=True, exist_ok=True)
    p = out / f"candidates_{piece}.json"
    p.write_text(json.dumps(doc, indent=2, ensure_ascii=False), encoding="utf-8")
    if verbose:
        print(f"  -> {p.name}  用时 {doc['elapsed_ms']} ms")
        for r in rows[:topk]:
            print(f"     #{r['rank']} {r['piece_id']}  score {r['score']:.3f}  "
                  f"RMSE {r['rmse_mm']:.3f}  边界 {r['boundary_contact']*100:.0f}%  "
                  f"{'接受' if r['accepted'] else '拒绝'}")
    return doc


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("piece")
    ap.add_argument("--topk", type=int, default=3)
    ap.add_argument("--mode", choices=["single", "pair", "library"], default="single")
    ap.add_argument("--candidate", default="")
    ap.add_argument("--include", default="")
    ap.add_argument("--library-id", default="")
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args()
    include = [x.strip() for x in a.include.split(",") if x.strip()] if a.include.strip() else None
    rank(a.piece, a.topk, verbose=not a.quiet, mode=a.mode,
         candidate=a.candidate.strip() or None, include=include,
         library_id=a.library_id.strip())


if __name__ == "__main__":
    main()
