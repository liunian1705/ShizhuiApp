#!/usr/bin/env python
"""
7.6 验收 —— 按《实施指南 v3.5》的新口径。

v3.5 相对 v3.4 的关键变化：
  · 实物库 7 片 / 21 对（13 真 + 8 假），主指标是「配对级 F1 ≥ 0.80」和「MRR ≥ 0.85」
  · 实物库**不报 Top-K**（只有 6 个候选，随机 Top-1 就有 1/6 = 16.7%，
    而按「21 对里 13 真」算，随机接受率的基线也不低）——Top-K 只在 30 片合成库上报
  · 配对必须按「对」去重，不能 A-B / B-A 各算一次（那是同一个判断）

用法：python eval_topk.py
"""
import csv
import json
import sys
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[2]
DATA = PROJECT / "data"
TRUTH = PROJECT / "truth" / "adjacency.csv"


def load_truth():
    if not TRUTH.is_file():
        sys.exit(f"缺真值文件 {TRUTH}（列：piece_a,piece_b,confirmed_by,note）")
    pairs = set()
    with open(TRUTH, encoding="utf-8") as f:
        for row in csv.DictReader(f):
            a, b = row["piece_a"].strip(), row["piece_b"].strip()
            if a and b:
                pairs.add(tuple(sorted((a, b))))
    return pairs


def main():
    truth = load_truth()
    docs = [json.loads(p.read_text(encoding="utf-8"))
            for p in sorted((DATA / "50_out").glob("candidates_*.json"))]
    if not docs:
        sys.exit("50_out 里没有 candidates_*.json，先跑 rank.py")

    predicted = set()          # 被接受的对（去重）
    seen_pairs = set()
    tp = fp = 0
    for doc in docs:
        piece = doc["piece_id"]
        for r in doc["all_pairs"]:
            pair = tuple(sorted((piece, r["piece_id"])))
            if pair in seen_pairs:
                continue
            seen_pairs.add(pair)
            if r["accepted"]:
                predicted.add(pair)

    tp = len(predicted & truth)
    fp = len(predicted - truth)
    fn = len(truth - predicted)
    prec = tp / (tp + fp) if tp + fp else None
    rec = tp / (tp + fn) if tp + fn else None
    f1 = (2 * prec * rec / (prec + rec)) if prec and rec else None

    # MRR：每片的第一名里，真正的邻居排第几
    rr = []
    no_neighbor = []
    for doc in docs:
        piece = doc["piece_id"]
        mine = {b if a == piece else a for a, b in truth if piece in (a, b)}
        if not mine:
            no_neighbor.append(piece)
            continue
        rows = sorted(doc["all_pairs"], key=lambda r: r["score"], reverse=True)
        rank = next((i + 1 for i, r in enumerate(rows) if r["piece_id"] in mine), None)
        rr.append(1.0 / rank if rank else 0.0)
    mrr = sum(rr) / len(rr) if rr else None

    res = {
        "library_size": len(docs),
        "truth_pairs": len(truth),
        "predicted_pairs": len(predicted),
        "confusion": {"tp": tp, "fp": fp, "fn": fn},
        "precision": None if prec is None else round(prec, 4),
        "recall": None if rec is None else round(rec, 4),
        "f1": None if f1 is None else round(f1, 4),
        "mrr": None if mrr is None else round(mrr, 4),
        "n_query_with_neighbor": len(rr),
    }
    (DATA / "50_out" / "eval.json").write_text(
        json.dumps(res, indent=2, ensure_ascii=False), encoding="utf-8")

    print(f"库大小 {res['library_size']} 片，真值 {res['truth_pairs']} 对，"
          f"预测接受 {res['predicted_pairs']} 对")
    print(f"  混淆 TP={tp} FP={fp} FN={fn}   P={res['precision']} R={res['recall']}")
    print(f"  配对级 F1 = {res['f1']}          （v3.5 主指标，要求 ≥ 0.80）")
    print(f"  MRR       = {res['mrr']}          （v3.5 主指标，要求 ≥ 0.85）")
    if no_neighbor:
        print(f"  注意：{len(no_neighbor)} 片在真值里没有邻居（{','.join(no_neighbor)}），不计入 MRR")
    if res["library_size"] < 7:
        print("  !! 只有 %d 片，够不上 v3.5 的 7 片实物库口径，结论只能当冒烟" % res["library_size"])


if __name__ == "__main__":
    main()
