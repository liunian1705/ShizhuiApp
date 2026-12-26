#!/usr/bin/env python
"""
单品重建流水线 —— 严格对应《实施指南 v3.4》5.1 / 5.2，路径对应 2.2 契约。

用法:
  python recon.py <piece> frames        # 5.1 抽帧（产品模式 raw.mp4 -> frames/）
  python recon.py <piece> feature       # 5.2 步骤 0
  python recon.py <piece> match         # 5.2 步骤 1
  python recon.py <piece> map           # 5.2 步骤 2
  python recon.py <piece> undistort     # 5.2 步骤 3
  python recon.py <piece> dense         # 5.2 步骤 4  (CUDA)
  python recon.py <piece> fuse          # 5.2 步骤 5  -> P0X_dense.ply
  python recon.py <piece> analyze       # 5.4 前两条：注册率 / 重投影
  python recon.py <piece> up-to-dense   # 0..4 串跑
  python recon.py <piece> all           # 全流程

与指南的唯一差异（COLMAP 3.13 上游改名，已实测为硬错误）：
  --SiftMatching.guided_matching 1  ->  --FeatureMatching.guided_matching 1
其余参数逐字照抄 5.2，未做任何"优化"。
"""
import argparse
import os
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve()
PROJECT = HERE.parents[2]                      # project/
WORKSPACE = PROJECT.parent                     # 工作区根
DATA = Path(os.environ.get("SHIZHUI_DATA_DIR", str(PROJECT / "data")))
DEFAULT_COLMAP = WORKSPACE / "tools" / "colmap-3.13.0" / "bin" / "colmap.exe"

TARGET_FRAMES = 40        # 5.1 原文「目标 30–50 张」，取中值；见方案 D-02


def colmap_exe() -> Path:
    env = os.environ.get("COLMAP_EXE")
    if env:
        return Path(env)
    for cand in (DEFAULT_COLMAP, DEFAULT_COLMAP.with_suffix("")):
        if cand.is_file():
            return cand
    return DEFAULT_COLMAP


def paths(piece: str):
    raw = DATA / "00_raw" / piece
    rec = DATA / "10_recon" / piece
    return raw, rec


def image_dir(piece: str, override: str | None = None) -> Path:
    """
    优先用归一化后的 10_recon/P0X/images（photometric.py 的产出）：
    曝光被拉平、低频光照被压平，特征点和稠密度都更稳。
    没跑过 prep 就退回原始 frames/ 或 00_raw/。
    """
    raw, rec = paths(piece)
    if override:
        return Path(override)
    norm = rec / "images"
    if norm.is_dir() and any(norm.glob("*.jpg")):
        return norm
    frames = raw / "frames"
    if frames.is_dir() and any(frames.glob("*.jpg")):
        return frames
    return raw


def call(argv, log_path: Path, dry: bool) -> int:
    """不用管道：stdout/stderr 直接落文件，避免 Windows 沙箱的管道限制。"""
    line = " ".join(str(a) for a in argv)
    print("  $ " + line)
    if dry:
        return 0
    log_path.parent.mkdir(parents=True, exist_ok=True)
    t0 = time.time()
    with open(log_path, "a", encoding="utf-8", errors="replace") as log:
        log.write(f"\n===== {time.strftime('%Y-%m-%d %H:%M:%S')} =====\n$ {line}\n")
        log.flush()
        rc = subprocess.call([str(a) for a in argv], stdout=log, stderr=subprocess.STDOUT)
        log.write(f"\n[rc={rc} elapsed={time.time() - t0:.1f}s]\n")
    print(f"    rc={rc}  {time.time() - t0:.1f}s  -> {log_path.name}")
    if rc != 0:
        tail = log_path.read_text(encoding="utf-8", errors="replace").splitlines()[-25:]
        print("    ---- 日志尾部 ----")
        for t in tail:
            print("    " + t)
        sys.exit(rc)
    return rc


# ---------------------------------------------------------------- 5.1 抽帧
def stage_frames(piece: str, dry: bool) -> None:
    raw, _ = paths(piece)
    video = raw / "raw.mp4"
    out = raw / "frames"
    if dry:
        print(f"  $ (cv2) 抽帧 {video} -> {out}, 每3帧取1 -> 清晰度筛 -> 均匀取 {TARGET_FRAMES}")
        return
    import cv2
    import numpy as np

    if not video.is_file():
        sys.exit(f"找不到 {video}")
    out.mkdir(parents=True, exist_ok=True)
    for old in out.glob("f_*.jpg"):
        old.unlink()

    cap = cv2.VideoCapture(str(video))
    frames, i = [], 0
    while True:
        ok, img = cap.read()
        if not ok:
            break
        if i % 3 == 0:
            g = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
            frames.append((i, img, float(cv2.Laplacian(g, cv2.CV_64F).var())))
        i += 1
    cap.release()
    if not frames:
        sys.exit("视频读不出帧")

    med = float(np.median([s for _, _, s in frames]))
    keep = [f for f in frames if f[2] >= med * 0.6]
    dropped = len(frames) - len(keep)

    # D-02：指南正文要求 30–50 张，代码却没做最后这一步
    if len(keep) > TARGET_FRAMES:
        idx = sorted(set(np.linspace(0, len(keep) - 1, TARGET_FRAMES).round().astype(int).tolist()))
        keep = [keep[k] for k in idx]

    for idx, img, _ in keep:
        cv2.imwrite(str(out / f"f_{idx:06d}.jpg"), img, [cv2.IMWRITE_JPEG_QUALITY, 95])

    print(f"    总帧 {i} -> 每3帧取1 得 {len(frames)} -> 去糊 -{dropped} -> 均匀取 {len(keep)}")
    print(f"    清晰度中位数 {med:.0f}，输出 {out}")


# ---------------------------------------------------------------- 5.2
def stage_feature(piece: str, dry: bool, images: str | None) -> None:
    raw, rec = paths(piece)
    call([
        colmap_exe(), "feature_extractor",
        "--database_path", rec / "db.db",
        "--image_path", image_dir(piece, images),
        "--ImageReader.single_camera", "1",
        "--ImageReader.camera_model", "OPENCV",
        "--SiftExtraction.max_image_size", "2000",
        "--SiftExtraction.estimate_affine_shape", "1",
    ], rec / "log_feature.txt", dry)


def stage_match(piece: str, dry: bool) -> None:
    _, rec = paths(piece)
    call([
        colmap_exe(), "exhaustive_matcher",
        "--database_path", rec / "db.db",
        # 指南原文 --SiftMatching.guided_matching，3.13 起改到 FeatureMatching 组
        "--FeatureMatching.guided_matching", "1",
    ], rec / "log_match.txt", dry)


def stage_map(piece: str, dry: bool, images: str | None) -> None:
    _, rec = paths(piece)
    (rec / "sparse").mkdir(parents=True, exist_ok=True)   # mapper 要求输出目录已存在
    call([
        colmap_exe(), "mapper",
        "--database_path", rec / "db.db",
        "--image_path", image_dir(piece, images),
        "--output_path", rec / "sparse",
    ], rec / "log_map.txt", dry)


def stage_undistort(piece: str, dry: bool, images: str | None) -> None:
    _, rec = paths(piece)
    call([
        colmap_exe(), "image_undistorter",
        "--image_path", image_dir(piece, images),
        "--input_path", rec / "sparse" / "0",
        "--output_path", rec / "dense",
        "--output_type", "COLMAP",
        "--max_image_size", "2000",
    ], rec / "log_undistort.txt", dry)


def stage_dense(piece: str, dry: bool) -> None:
    _, rec = paths(piece)
    call([
        colmap_exe(), "patch_match_stereo",
        "--workspace_path", rec / "dense",
        "--workspace_format", "COLMAP",
        "--PatchMatchStereo.geom_consistency", "true",
    ], rec / "log_dense.txt", dry)


def stage_fuse(piece: str, dry: bool) -> None:
    _, rec = paths(piece)
    call([
        colmap_exe(), "stereo_fusion",
        "--workspace_path", rec / "dense",
        "--workspace_format", "COLMAP",
        "--input_type", "geometric",
        "--output_path", rec / f"{piece}_dense.ply",
    ], rec / "log_fuse.txt", dry)


def stage_analyze(piece: str, dry: bool) -> None:
    _, rec = paths(piece)
    log = rec / "log_analyze.txt"
    call([colmap_exe(), "model_analyzer", "--path", rec / "sparse" / "0"], log, dry)
    if dry:
        return
    txt = log.read_text(encoding="utf-8", errors="replace")
    keys = ("Registered images", "Points", "Mean reprojection error", "Mean track length")
    print("    ---- 5.4 前两条 ----")
    for line in txt.splitlines():
        if any(k in line for k in keys):
            print("    " + line.strip())


def stage_prep(piece: str, dry: bool) -> None:
    """光照/曝光归一化（指南 9.3 提到的「增益归一化」，这里补实现）"""
    _, rec = paths(piece)
    call([sys.executable, HERE.parent / "photometric.py", piece],
         rec / "log_prep.txt", dry)


def stage_scale(piece: str, dry: bool) -> None:
    """5.3 ArUco 尺度"""
    _, rec = paths(piece)
    call([sys.executable, HERE.parent / "aruco_scale.py", piece],
         rec / "log_scale.txt", dry)


STAGES = {
    "prep": stage_prep,
    "scale": stage_scale,
    "frames": stage_frames,
    "feature": stage_feature,
    "match": stage_match,
    "map": stage_map,
    "undistort": stage_undistort,
    "dense": stage_dense,
    "fuse": stage_fuse,
    "analyze": stage_analyze,
}
ORDER = ["frames", "prep", "feature", "match", "map", "undistort", "dense", "fuse", "scale"]
UPTO = ["feature", "match", "map", "undistort", "dense"]


def main() -> None:
    ap = argparse.ArgumentParser(description="单品重建流水线（指南 5.1/5.2）")
    ap.add_argument("piece", help="碎片编号，如 P00 或 P03")
    ap.add_argument("stage", choices=ORDER + ["scale", "analyze", "up-to-dense", "all"])
    ap.add_argument("--images", default=None, help="覆盖图片目录（受控模式用）")
    ap.add_argument("--dry-run", action="store_true", help="只打印命令，不执行")
    a = ap.parse_args()

    if not a.dry_run and not colmap_exe().is_file():
        sys.exit(f"找不到 COLMAP: {colmap_exe()}（设 COLMAP_EXE 环境变量）")

    todo = ORDER if a.stage == "all" else UPTO if a.stage == "up-to-dense" else [a.stage]
    for st in todo:
        print(f"== {a.piece} / {st}")
        fn = STAGES[st]
        if st in ("feature", "map", "undistort"):
            fn(a.piece, a.dry_run, a.images)
        elif st == "frames":
            fn(a.piece, a.dry_run)
        else:
            fn(a.piece, a.dry_run)


if __name__ == "__main__":
    main()
