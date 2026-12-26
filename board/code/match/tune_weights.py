#!/usr/bin/env python
"""
7.4 的权重搜索 —— 按《实施指南 v3.5》：留一法（LOO）+ 网格搜索。

v3.5 原文：在 7 片实物库上全配对（21 对），每次留 1 片做验证、其余 6 片搜权重，
w_shape ∈ [0.5, 0.9]、w_pattern ∈ [0.1, 0.4]，取配对级 F1 最高的一组。
理由：21 对样本搜三个权重很容易过拟合，留一法能看出"换一片还灵不灵"。

用法：
  python tune_weights.py            # 用 50_out 里已有的 all_pairs 结果
  python tune_weights.py --write    # 把搜到的权重写进 rank.py 的常量
"""
import argparse
import csv
import itertools
import json
import re
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[2]
DATA = PROJECT / "data"
TRUTH = PROJECT / "truth" / "adjacency.csv"
RANK = Path(__file__).resolve().parent / "rank.py"

W_SHAPE = [round(x, 2) for x in [i / 100 for i in range(50, 91, 5)]]
W_PATTERN = [round(x, 2) for x in [i / 100 for i in range(10, 41, 5)]]


def load_truth():
    pairs = set()
    with open(TRUTH, encoding="utf-8") as f:
        for row in csv.DictReader(f):
            a, b = row["piece_a"].strip(), row["piece_b"].strip()
            if a and b:
                pairs.add(tuple(sorted((a, b))))
    return pairs


def load_scores():
    """{(a,b) 有序对} -> {shape, pattern}"""
    out = {}
    for p in sorted((DATA / "50_out").glob("candidates_*.json")):
        doc = json.loads(p.read_text(encoding="utf-8"))
        for r in doc["all_pairs"]:
            out[(doc["piece_id"], r["piece_id"])] = {
                "shape": r["shape"], "pattern": r["pattern"]}
    return out


def fuse(s, ws, wp, has_pattern):
    if not has_pattern:
        return s["shape"]          # 没有纹饰数据时，形就是全部
    total = ws + wp
    return (ws * s["shape"] + wp * (s["pattern"] or 0.0)) / total


def f1_at(scores, truth, ws, wp, thresh=0.35):
    """给定权重与阈值，算配对级 F1（按无序对去重，只取一个方向）"""
    pred = set()
    for (a, b), s in scores.items():
        if (b, a) in scores and a > b:
            continue                 # 同一对只算一次
        has_p = s["pattern"] is not None
        if fuse(s, ws, wp, has_p) >= thresh:
            pred.add(tuple(sorted((a, b))))
    tp = len(pred & truth)
    fp = len(pred - truth)
    fn = len(truth - pred)
    if tp == 0:
        return 0.0
    prec, rec = tp / (tp + fp), tp / (tp + fn)
    return 2 * prec * rec / (prec + rec)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--write", action="store_true", help="写回 rank.py")
    a = ap.parse_args()

    truth = load_truth()
    scores = load_scores()
    pieces = sorted({p for pair in scores for p in pair})
    has_pattern = any(s["pattern"] is not None for s in scores.values())
    print(f"库 {len(pieces)} 片，{len(truth)} 对真值，"
          f"{'有' if has_pattern else '无'}纹饰数据")

    if not has_pattern:
        print("  !! 全部 pattern=None：退化成「形单独打分」，没有可搜的空间。")
        print("     等有彩色断口数据（P0X_dense.ply 带 RGB）再跑。")
        best = (1.0, 0.0, f1_at(scores, truth, 1.0, 0.0))
        print(f"     当前（等效 w_shape=1.0）配对级 F1 = {best[2]:.3f}")
        return

    folds = []
    for held in pieces:
        train = {k: v for k, v in scores.items() if held not in k}
        test = {k: v for k, v in scores.items() if held in k}
        t_train = {p for p in truth if held not in p}      # 训练折只用来搜权重
        best_w, best_f = (0.65, 0.30), -1.0
        for ws, wp in itertools.product(W_SHAPE, W_PATTERN):
            f = f1_at(train, t_train, ws, wp)
            if f > best_f:
                best_f, best_w = f, (ws, wp)
        f_test = f1_at(test, truth, best_w[0], best_w[1])
        folds.append((held, best_w, round(best_f, 3), round(f_test, 3)))
        print(f"  留出 {held}: 训练折选 w=({best_w[0]:.2f},{best_w[1]:.2f}) "
              f"训练 F1={best_f:.3f}  留出 F1={f_test:.3f}")

    mean_test = sum(f[3] for f in folds) / len(folds)
    from collections import Counter
    common = Counter(f[1] for f in folds).most_common(1)[0]
    print(f"\n  留一法平均留出 F1 = {mean_test:.3f}")
    print(f"  最常被选中的权重 w_shape={common[0][0]:.2f} w_pattern={common[0][1]:.2f}"
          f"（{common[1]}/{len(folds)} 折）")

    if a.write:
        s = RANK.read_text(encoding="utf-8")
        s2 = re.sub(r"W_SHAPE, W_PATTERN, W_TEXT = [\d.]+, [\d.]+, [\d.]+",
                    f"W_SHAPE, W_PATTERN, W_TEXT = {common[0][0]:.2f}, "
                    f"{common[0][1]:.2f}, {1.0 - common[0][0] - common[0][1]:.2f}", s)
        RANK.write_text(s2, encoding="utf-8")
        print("  已写回 rank.py")


if __name__ == "__main__":
    main()
