#!/usr/bin/env python
"""
增益归一化 + 平场校正 —— 把「必须双柔光 + 硫酸纸 + 锁死五个参数」降级成「随便一盏灯、自动曝光也行」。

指南 9.3 的原话是：产品模式只锁「禁止变焦」，其余四个参数「都能被算法兜住（增益归一化、
自动白平衡纠偏）」。但全书没写这个归一化长什么样，这里把它补上。

做两件事：
  1) 逐帧增益：把每帧亮度中位数拉到数据集中位数 —— 抵消自动曝光漂移
  2) 半强度平场：除以低频光照场 —— 抵消单侧灯、硬阴影造成的明暗不均
     （只做 50%，避免把陶瓷本身的低频纹样一起抹掉）

输出到 10_recon/P0X/images/，文件名不变，后面 feature/mapper/undistorter 都指这里。
顺带解决了 meta.json 与图片同目录导致的 BITMAP_ERROR。
"""
import argparse
import os
import json
import sys
from pathlib import Path

import cv2
import numpy as np

PROJECT = Path(__file__).resolve().parents[2]
DATA = Path(os.environ.get("SHIZHUI_DATA_DIR", str(PROJECT / "data")))
TARGET_MEDIAN = 0.46        # 目标亮度中位数（0-1）
GAIN_CLIP = (0.45, 2.6)     # 单帧增益允许范围，超出说明数据本身有问题
FLAT_STRENGTH = 0.5         # 平场强度，0=不做，1=全量


def list_sources(piece: str, prefer: str = "images"):
    raw = DATA / "00_raw" / piece
    if not raw.is_dir():
        sys.exit(f"找不到 {raw}")
    frames = raw / "frames"
    if frames.is_dir() and any(frames.glob("*.jpg")):
        return sorted(frames.glob("*.jpg")), "product"
    jpgs = sorted(p for p in raw.glob("*.jpg") if not p.name.lower().startswith("card"))
    if not jpgs:
        sys.exit(f"{raw} 里没有 jpg（产品模式要先跑 recon.py frames）")
    return jpgs, "controlled"


def low_freq_field(gray: np.ndarray, scale: int = 24) -> np.ndarray:
    """低频光照场：缩到 1/scale 再模糊，回来时双线性放大。"""
    h, w = gray.shape
    small = cv2.resize(gray, (max(4, w // scale), max(4, h // scale)),
                       interpolation=cv2.INTER_AREA)
    small = cv2.GaussianBlur(small, (0, 0), sigmaX=max(1.0, small.shape[1] / 12.0))
    field = cv2.resize(small, (w, h), interpolation=cv2.INTER_LINEAR)
    return field / (field.mean() + 1e-9)


def process_one(path: Path, clahe_clip: float = 0.0) -> tuple[np.ndarray, dict]:
    img = cv2.imread(str(path), cv2.IMREAD_COLOR)
    if img is None:
        raise RuntimeError(f"读不出 {path}")
    f = img.astype(np.float32) / 255.0
    gray = cv2.cvtColor((f * 255).astype(np.uint8), cv2.COLOR_BGR2GRAY).astype(np.float32) / 255.0
    before = float(np.median(gray))

    field = low_freq_field(gray)
    f = f / (1.0 + FLAT_STRENGTH * (field[..., None] - 1.0))
    f = np.clip(f, 0.0, 1.0)

    g2 = cv2.cvtColor((f * 255).astype(np.uint8), cv2.COLOR_BGR2GRAY).astype(np.float32) / 255.0
    gain = TARGET_MEDIAN / (float(np.median(g2)) + 1e-6)
    gain = float(np.clip(gain, *GAIN_CLIP))
    f = np.clip(f * gain, 0.0, 1.0)

    info = {"before": round(before, 4), "gain": round(gain, 4),
            "flat_range": [round(float(field.min()), 3), round(float(field.max()), 3)]}
    return (f * 255.0 + 0.5).astype(np.uint8), info


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("piece")
    ap.add_argument("--force", action="store_true", help="已存在也重做")
    ap.add_argument("--clahe", type=float, default=0.0, help="局部对比度增强强度，0=关；低纹理物体用 2.0-3.0")
    ap.add_argument("--out", default="images", help="输出子目录名")
    a = ap.parse_args()

    srcs, mode = list_sources(a.piece)
    rec = DATA / "10_recon" / a.piece
    out = rec / a.out
    out.mkdir(parents=True, exist_ok=True)

    report = {"piece_id": a.piece, "mode": mode, "n": len(srcs),
              "flat_strength": FLAT_STRENGTH, "target_median": TARGET_MEDIAN, "frames": []}
    for p in srcs:
        dst = out / p.name
        if dst.exists() and not a.force:
            continue
        img, info = process_one(p, a.clahe)
        cv2.imwrite(str(dst), img, [cv2.IMWRITE_JPEG_QUALITY, 95])
        info["file"] = p.name
        report["frames"].append(info)

    if report["frames"]:
        g = np.array([f["gain"] for f in report["frames"]])
        b = np.array([f["before"] for f in report["frames"]])
        clamped = int(np.sum((g <= GAIN_CLIP[0] + 1e-6) | (g >= GAIN_CLIP[1] - 1e-6)))
        report["gain_median"] = round(float(np.median(g)), 3)
        report["gain_range"] = [round(float(g.min()), 3), round(float(g.max()), 3)]
        report["median_before_range"] = [round(float(b.min()), 3), round(float(b.max()), 3)]
        report["clamped"] = clamped
        (rec / "photometric.json").write_text(json.dumps(report, indent=2), encoding="utf-8")

        print(f"[prep] {len(report['frames'])} 帧 → {out}")
        print(f"    亮度中位数 处理前 {b.min():.2f}–{b.max():.2f}，"
              f"增益 {g.min():.2f}–{g.max():.2f}（中位 {np.median(g):.2f}）")
        if clamped:
            print(f"    !! {clamped} 帧增益打到了限幅，说明曝光差得超过 2 倍："
                  f"这些帧的画质很可能已经废了，建议重拍")
        if b.max() - b.min() > 0.25:
            print(f"    !! 帧间亮度差 {b.max() - b.min():.2f}，偏大；已尽量拉平，"
                  f"但过曝/欠曝的细节救不回来")
    else:
        print("[prep] 全部已存在，跳过")


if __name__ == "__main__":
    main()
