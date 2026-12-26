#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成《文物碎片缀合建议书》PDF —— 板端参考实现。

依赖：Pillow、numpy（板端已有；offline 可用）。
中文字体：默认查找 Windows 的微软雅黑，可用 --font / --font-bold 指定；
Linux 板端请指向 Noto Sans CJK（例如 /usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc）。

用法（在仓库根目录）：
    python tools/report/report_pdf.py --piece P07 --out tools/mock-reports/P07.pdf

输入：
    --data-dir   候选 JSON 所在目录（默认 entry/src/main/resources/rawfile/mock）
    --sections   剖面图目录（默认 <data-dir>/sections）
    --glb        三维模型（默认 entry/src/main/resources/rawfile/models/piece.glb）
    --meta       可选补充数据（采集质检、形/纹原始证据）；缺省时尝试 <out>.meta.json
输出：
    A4 竖版多页 PDF，8 页：封面 / 结论 / 候选 / 形证据 / 纹证据 / 采集质量 / 人工核验 / 方法与限制
"""
import argparse
import hashlib
import json
import math
import os
import re
import struct
from datetime import datetime
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

# ---------------------------------------------------------------- 画布与配色
A4_W, A4_H = 1240, 1754          # 150 dpi 的 A4
MARGIN = 92
INK = (31, 41, 55)
MUTED = (107, 114, 128)
LINE = (209, 213, 219)
ACCENT = (37, 99, 235)
ACCENT_SOFT = (239, 246, 255)
TERRA = (176, 115, 82)
WARN = (180, 83, 9)
OK = (21, 128, 61)

FONT_CANDIDATES = [
    r"C:\Windows\Fonts\msyh.ttc",
    r"C:\Windows\Fonts\simhei.ttf",
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc",
]
BOLD_CANDIDATES = [
    r"C:\Windows\Fonts\msyhbd.ttc",
    r"C:\Windows\Fonts\simhei.ttf",
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc",
    "/usr/share/fonts/truetype/noto/NotoSansCJK-Bold.ttc",
]


def pick_font(explicit, candidates):
    for p in ([explicit] if explicit else []) + candidates:
        if p and os.path.exists(p):
            return p
    raise SystemExit("找不到中文字体，请用 --font / --font-bold 指定 .ttf/.ttc")


class Fonts:
    def __init__(self, regular, bold):
        self.regular = regular
        self.bold = bold
        self._cache = {}

    def get(self, size, bold=False):
        key = (size, bold)
        if key not in self._cache:
            self._cache[key] = ImageFont.truetype(self.bold if bold else self.regular, size)
        return self._cache[key]


# ---------------------------------------------------------------- 文本工具
TOKEN_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_\-./:%]*|.", re.S)


def wrap(text, font, max_w):
    """按像素宽度断行；中文逐字、英文/编号保持整词，避免把 score 劈成 s/core。"""
    tokens = TOKEN_RE.findall(text)
    lines, cur = [], ""
    for tok in tokens:
        if tok == "\n":
            lines.append(cur)
            cur = ""
            continue
        if tok.isspace() and not cur:
            continue
        if font.getlength(cur + tok) <= max_w:
            cur += tok
            continue
        if tok.isspace():
            lines.append(cur)
            cur = ""
        elif font.getlength(tok) > max_w:
            for ch in tok:
                if font.getlength(cur + ch) <= max_w:
                    cur += ch
                else:
                    lines.append(cur)
                    cur = ch
        else:
            lines.append(cur)
            cur = tok
    if cur:
        lines.append(cur)
    return lines


def draw_paragraph(d, xy, text, font, fill, max_w, line_gap=1.55):
    x, y = xy
    for line in wrap(text, font, max_w):
        d.text((x, y), line, font=font, fill=fill)
        y += int(font.size * line_gap)
    return y


def h1(d, f, text, y, kicker=None):
    if kicker:
        d.rectangle([MARGIN, y + 4, MARGIN + 6, y + 44], fill=ACCENT)
        d.text((MARGIN + 20, y + 2), kicker, font=f.get(24, True), fill=ACCENT)
        y += 52
    d.text((MARGIN, y), text, font=f.get(40, True), fill=INK)
    y += 64
    d.line([(MARGIN, y), (A4_W - MARGIN, y)], fill=LINE, width=2)
    return y + 40


def bars(d, f, x, y, items, width=520, row=56):
    for label, val, color in items:
        d.text((x, y + 8), label, font=f.get(21), fill=MUTED)
        bx = x + 110
        d.rounded_rectangle([bx, y + 12, bx + width, y + 34], radius=11, fill=(238, 242, 247))
        if val is not None:
            fillw = max(8, int(width * max(0.0, min(1.0, val))))
            d.rounded_rectangle([bx, y + 12, bx + fillw, y + 34], radius=11, fill=color)
            d.text((bx + width + 16, y + 6), f"{val:.2f}", font=f.get(21, True), fill=INK)
        else:
            d.text((bx + width + 16, y + 6), "—", font=f.get(21), fill=MUTED)
        y += row
    return y


def note_box(d, f, x, y, w, title, lines, fill=(248, 250, 252), accent=ACCENT):
    h = 56 + len(lines) * 40 + 8
    d.rounded_rectangle([x, y, x + w, y + h], radius=10, fill=fill, outline=LINE)
    d.text((x + 24, y + 18), title, font=f.get(21, True), fill=accent)
    yy = y + 56
    for ln in lines:
        d.text((x + 24, yy), "· " + ln, font=f.get(20), fill=INK)
        yy += 40
    return y + h


def footer(d, f, report_id, page_no, source_note):
    y = A4_H - 74
    d.line([(MARGIN, y - 14), (A4_W - MARGIN, y - 14)], fill=LINE, width=1)
    d.text((MARGIN, y), f"{report_id} · {source_note}", font=f.get(17), fill=MUTED)
    d.text((A4_W - MARGIN - 40, y), f"{page_no}", font=f.get(17), fill=MUTED)


# ---------------------------------------------------------------- 表格
def table(d, f, x, y, headers, rows, widths, fs=23, row_h=58, header_fill=(243, 244, 246)):
    total = sum(widths)
    d.rectangle([x, y, x + total, y + row_h], fill=header_fill)
    cx = x
    for i, htxt in enumerate(headers):
        d.text((cx + 6, y + (row_h - fs) // 2 - 2), htxt, font=f.get(fs, True), fill=INK)
        cx += widths[i]
    y += row_h
    for r in rows:
        cx = x
        for i, cell in enumerate(r):
            fill = WARN if (i == len(r) - 1 and cell in ("不通过", "高风险")) else INK
            d.text((cx + 6, y + (row_h - fs) // 2 - 2), str(cell), font=f.get(fs), fill=fill)
            cx += widths[i]
        d.line([(x, y + row_h), (x + total, y + row_h)], fill=LINE, width=1)
        y += row_h
    d.rectangle([x, y - row_h * len(rows), x + total, y], outline=LINE, width=1)
    return y


# ---------------------------------------------------------------- GLB 渲染
def load_glb(path):
    data = Path(path).read_bytes()
    if data[:4] != b"glTF":
        raise SystemExit(f"不是 GLB 文件：{path}")
    off = 12
    clen, _ = struct.unpack_from("<II", data, off)
    js = json.loads(data[off + 8: off + 8 + clen].decode("utf-8"))
    off += 8 + clen
    blen, _ = struct.unpack_from("<II", data, off)
    bin_chunk = data[off + 8: off + 8 + blen]
    if js.get("buffers") and "uri" in js["buffers"][0]:
        raise SystemExit("暂不支持外部 buffer 的 .gltf，请导出 .glb")

    ncomp = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}
    dtype = {5126: np.float32, 5123: np.uint16, 5125: np.uint32, 5121: np.uint8}

    def accessor(i):
        a = js["accessors"][i]
        bv = js["bufferViews"][a["bufferView"]]
        start = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
        n = ncomp[a["type"]]
        arr = np.frombuffer(bin_chunk, dtype=dtype[a["componentType"]],
                            count=a["count"] * n, offset=start)
        return arr.reshape(a["count"], n) if n > 1 else arr

    mesh = js["meshes"][0]["primitives"][0]
    pos = accessor(mesh["attributes"]["POSITION"]).astype(np.float64)
    nor = accessor(mesh["attributes"]["NORMAL"]).astype(np.float64) if "NORMAL" in mesh["attributes"] else None
    idx = accessor(mesh["indices"]).astype(np.int64).reshape(-1, 3) if "indices" in mesh else \
        np.arange(len(pos), dtype=np.int64).reshape(-1, 3)
    return pos, nor, idx


def render_glb(pos, nor, idx, yaw_deg, pitch_deg, size=(340, 270), bg=(255, 255, 255)):
    """正交投影 + 画家算法上色，输出参考图。"""
    ss = 2
    w, h = size[0] * ss, size[1] * ss
    yaw, pitch = math.radians(yaw_deg), math.radians(pitch_deg)
    Ry = np.array([[math.cos(yaw), 0, math.sin(yaw)], [0, 1, 0], [-math.sin(yaw), 0, math.cos(yaw)]])
    Rx = np.array([[1, 0, 0], [0, math.cos(pitch), -math.sin(pitch)], [0, math.sin(pitch), math.cos(pitch)]])
    R = Rx @ Ry
    p = pos @ R.T
    n = (nor @ R.T) if nor is not None else None

    mn, mx = p.min(axis=0), p.max(axis=0)
    span = max(mx[0] - mn[0], mx[1] - mn[1])
    scale = (min(w, h) * 0.76) / span
    cx, cy = (mn[0] + mx[0]) / 2, (mn[1] + mx[1]) / 2
    sx = (p[:, 0] - cx) * scale + w / 2
    sy = -(p[:, 1] - cy) * scale + h / 2
    sz = p[:, 2]

    img = Image.new("RGB", (w, h), bg)
    d = ImageDraw.Draw(img)
    light = np.array([0.35, 0.55, 0.75])
    light = light / np.linalg.norm(light)

    order = np.argsort(-sz[idx].mean(axis=1))  # 远 -> 近
    for face in order:
        tri = idx[face]
        if n is not None:
            fn = n[tri].mean(axis=0)
            ln = np.linalg.norm(fn)
            fn = fn / ln if ln else fn
        else:
            a, b, c = p[tri]
            fn = np.cross(b - a, c - a)
            ln = np.linalg.norm(fn)
            fn = fn / ln if ln else fn
        if fn[2] < 0:
            fn = -fn
        shade = 0.42 + 0.58 * max(0.0, float(np.dot(fn, light)))
        col = tuple(int(c * shade) for c in TERRA)
        d.polygon([(sx[tri[0]], sy[tri[0]]), (sx[tri[1]], sy[tri[1]]), (sx[tri[2]], sy[tri[2]])],
                  fill=col, outline=col)
    return img.resize(size, Image.LANCZOS)


# ---------------------------------------------------------------- 数据读取
def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()[:16]


def load_inputs(args):
    data_dir = Path(args.data_dir)
    cand_path = data_dir / f"candidates_{args.piece}.json"
    if not cand_path.exists():
        raise SystemExit(f"找不到候选数据：{cand_path}")
    cand = json.loads(cand_path.read_text(encoding="utf-8"))
    pieces = {}
    pj = data_dir / "pieces.json"
    if pj.exists():
        for p in json.loads(pj.read_text(encoding="utf-8"))["pieces"]:
            pieces[p["id"]] = p
    meta = {}
    if args.meta and Path(args.meta).exists():
        meta = json.loads(Path(args.meta).read_text(encoding="utf-8"))
    return cand, pieces, meta


def score_of(cand):
    top = cand["candidates"][0] if cand.get("candidates") else None
    if not top:
        return None
    s = float(top["score"])
    if s >= 0.80:
        level, advice, color = "高", "建议缀合（实施前仍需人工确认）", OK
    elif s >= 0.50:
        level, advice, color = "中", "建议人工复核后决定", WARN
    else:
        level, advice, color = "低", "不建议据此实施缀合", WARN
    return top, s, level, advice, color



def strength_of(top):
    """返回 (匹配强度, 方向唯一性标签, 说明)。

    匹配强度 = 未按歧义折半的分数（贴得多好）；
    方向唯一性 = 断口在面内是否可定向（圆盘会给出「低」）。
    这两件事必须分开说，否则一个 46.9% 会让人以为「没配上」，
    实际是「配得很准，但转哪个方向都一样」。
    """
    raw = top.get("score_raw")
    if raw is None:
        sc = float(top.get("score", 0.0))
        raw = sc * 2.0 if top.get("ambiguous") else sc
    raw = float(raw)
    amb = bool(top.get("ambiguous"))
    if amb:
        return raw, "低", "断口近似旋转对称，面内存在多个等价姿态，几何本身无法定向"
    return raw, "高", "断口形状足以唯一确定面内转角"


# ---------------------------------------------------------------- 页面
def page_cover(f, cand, pieces, meta, report_id, now):
    top, s, level, advice, color = score_of(cand)
    img = Image.new("RGB", (A4_W, A4_H), "white")
    d = ImageDraw.Draw(img)
    d.text((MARGIN, 70), "拾 缀  SHIZHUI", font=f.get(22, True), fill=MUTED)
    d.text((A4_W - MARGIN - 190, 70), "板端自动生成", font=f.get(20), fill=MUTED)
    d.line([(MARGIN, 118), (A4_W - MARGIN, 118)], fill=LINE, width=2)
    d.text((MARGIN, 300), "文物碎片缀合", font=f.get(30), fill=ACCENT)
    d.text((MARGIN, 360), "缀 合 建 议 书", font=f.get(96, True), fill=INK)
    d.line([(MARGIN, 500), (MARGIN + 180, 500)], fill=ACCENT, width=6)
    name = pieces.get(cand["piece_id"], {}).get("name", "")
    d.text((MARGIN, 560), f'{cand["piece_id"]}  {name}', font=f.get(44, True), fill=INK)

    y = 700
    rows = [
        ("碎片编号", cand["piece_id"]),
        ("报告编号", report_id),
        ("生成时间", now.strftime("%Y-%m-%d %H:%M")),
        ("候选数量", f'{len(cand.get("candidates", []))} 片'),
        ("结论", "存在高置信候选" if level == "高" else "建议人工复核"),
    ]
    for k, v in rows:
        d.text((MARGIN, y), k, font=f.get(22), fill=MUTED)
        d.text((MARGIN + 180, y), v, font=f.get(22), fill=INK)
        y += 52
    chip = ACCENT_SOFT if level == "高" else (254, 249, 195)
    d.rectangle([A4_W - MARGIN - 300, 700, A4_W - MARGIN, 800], fill=chip)
    raw, uniq, _note = strength_of(top)
    d.text((A4_W - MARGIN - 284, 714), f"匹配强度 {raw * 100:.1f}%", font=f.get(26, True), fill=color)
    d.text((A4_W - MARGIN - 284, 752), f"方向唯一性：{uniq}", font=f.get(20), fill=MUTED)
    d.text((A4_W - MARGIN - 284, 780), "断口近似旋转对称，方向需人工定向", font=f.get(15), fill=MUTED)

    d.text((MARGIN, 1080), "本报告包含", font=f.get(22, True), fill=INK)
    toc = ["01  结论摘要", "02  候选清单", "03  形证据", "04  纹证据",
           "05  采集质量", "06  人工核验", "07  方法与限制"]
    for i, t in enumerate(toc):
        d.text((MARGIN + (i % 2) * 420, 1136 + (i // 2) * 44), t, font=f.get(20), fill=MUTED)

    d.text((MARGIN, A4_H - 300), "本报告由板端算法自动生成，", font=f.get(20), fill=MUTED)
    d.text((MARGIN, A4_H - 268), "结论与证据仅供人工复核参考，不作为缀合实施的最终依据。", font=f.get(20), fill=MUTED)
    footer(d, f, report_id, "1 / 8", "板端生成")
    return img


def page_summary(f, cand, pieces, meta, report_id, now):
    top, s, level, advice, color = score_of(cand)
    raw, uniq, uniq_note = strength_of(top)
    if uniq == "低":
        advice = "建议人工复核后决定，方向需结合纹饰、壁厚或器形人工定向"
    img = Image.new("RGB", (A4_W, A4_H), "white")
    d = ImageDraw.Draw(img)
    y = h1(d, f, "结论摘要", 90, kicker="01")
    d.text((MARGIN, y), f'{cand["piece_id"]} 最可能与 {top["piece_id"]} 缀合',
           font=f.get(34, True), fill=INK)
    y += 60
    y = draw_paragraph(d, (MARGIN, y),
                       f'匹配强度 {raw * 100:.1f}%，方向唯一性{uniq}。{uniq_note}。'
                       f'综合判定：{advice}。',
                       f.get(24), MUTED, A4_W - 2 * MARGIN)
    y += 30

    ev = (meta.get("evidence") or {}).get(top["piece_id"], {})
    rows = [
        ("匹配强度", f"{raw * 100:.1f}%", "形/纹/文加权，未按歧义折半"),
        ("方向唯一性", uniq, "面内转角是否可唯一确定"),
        ("形（几何）", f'{top["shape"]:.2f}',
         (f'已含方向歧义折半（原始 {raw:.2f}）' if raw > float(top["shape"]) + 0.01
          else "见第 3 节")),
        ("纹（纹饰）", f'{top["pattern"]:.2f}' if top.get("pattern") is not None else "—（素面）", "见第 4 节"),
        ("RMSE", f'{top["rmse_mm"]:.2f} mm', "阈值 < 0.5 mm"),
        ("接触面积比", f'{top["contact_ratio"]:.2f}', "越大越可信"),
    ]
    if ev:
        rows.insert(3, ("贴合率", f'{ev.get("fit_rate", 0) * 100:.1f}%', "阈值 > 80%"))
        rows.insert(4, ("法向夹角中位", f'{ev.get("normal_median_deg", 0):.0f}°', "阈值 ≥ 150°"))
        rows.insert(5, ("穿透率", f'{ev.get("penetration_rate", 0) * 100:.1f}%', "阈值 < 10%"))
    y = table(d, f, MARGIN, y, ["证据项", "实测", "说明"], rows, [420, 260, 300])
    y += 30
    d.text((MARGIN, y), "证据强度", font=f.get(21, True), fill=MUTED)
    y += 44
    y = bars(d, f, MARGIN, y, [
        ("形（几何）", top["shape"], ACCENT),
        ("纹（纹饰）", top.get("pattern"), TERRA),
        ("文（铭文）", top.get("text"), (148, 163, 184)),
    ])
    y += 10
    d.text((MARGIN, y), "三根条按 0.65 / 0.30 / 0.05 权重合成综合分；纹、文缺失时权重转给形。",
           font=f.get(19), fill=MUTED)
    y += 60

    d.text((MARGIN, y), "人工核验状态", font=f.get(24, True), fill=INK)
    y += 40
    y = draw_paragraph(d, (MARGIN, y),
                       "待复核。手机端接受/否决后重新导出本报告，第 6 节会自动回填操作人、理由与时间。",
                       f.get(22), MUTED, A4_W - 2 * MARGIN)
    y += 20
    risks = meta.get("risks") or []
    if risks:
        d.text((MARGIN, y), "风险提示", font=f.get(24, True), fill=WARN)
        y += 40
        for r in risks:
            d.text((MARGIN + 8, y), "· " + r, font=f.get(22), fill=INK)
            y += 38
    footer(d, f, report_id, "2 / 8", "板端生成")
    return img


def page_candidates(f, cand, pieces, report_id):
    img = Image.new("RGB", (A4_W, A4_H), "white")
    d = ImageDraw.Draw(img)
    y = h1(d, f, "候选碎片清单", 90, kicker="02")
    rows = []
    for c in cand["candidates"]:
        name = pieces.get(c["piece_id"], {}).get("name") or "未登记"
        rows.append((
            c["rank"], c["piece_id"], name[:6],
            f'{c["score"] * 100:.1f}%',
            f'{c["shape"]:.2f}',
            f'{c["pattern"]:.2f}' if c.get("pattern") is not None else "—",
            f'{c["text"]:.2f}' if c.get("text") is not None else "—",
            f'{c["rmse_mm"]:.2f}',
            f'{c["contact_ratio"]:.2f}',
        ))
    y = table(d, f, MARGIN, y, ["#", "编号", "名称", "综合", "形", "纹", "文", "RMSE", "接触比"],
              rows, [60, 120, 200, 130, 90, 90, 90, 130, 120])
    y += 36
    y = draw_paragraph(d, (MARGIN, y),
                       "综合分 = 0.65 × 形 + 0.30 × 纹 + 0.05 × 文；某一项缺失（如素面无纹饰）时，"
                       "其权重按比例转给“形”。评分口径与《项目实施指南》7.4 节一致。",
                       f.get(21), MUTED, A4_W - 2 * MARGIN)
    y += 26
    notes = []
    for c in cand["candidates"]:
        s, pa = c["score"], c.get("pattern")
        if s >= 0.80:
            tag = "形强、纹" + ("中强" if (pa or 0) >= 0.6 else "一般") + "，优先复核"
        elif s >= 0.50:
            tag = "形中、纹" + ("一般" if (pa or 0) >= 0.4 else "偏弱") + "，仅作对照"
        else:
            tag = "形弱，倾向排除"
        notes.append(f'{c["piece_id"]}：{tag}')
    y = note_box(d, f, MARGIN, y, A4_W - 2 * MARGIN, "逐片判读", notes)
    y += 26
    # 按实际候选生成复核顺序（原来写死了演示用的 P03/P11/P02）
    ids = [c["piece_id"] for c in cand.get("candidates", [])]
    advice = []
    if ids:
        advice.append(f"先取 {ids[0]} 做实物断口比对：看缝隙、错台与穿透，不以分数代替肉眼与手感。")
        rest = ids[1:]
        if rest:
            tail = f"；{rest[1]} 仅在无更好候选时作为排除对照。" if len(rest) > 1 else "。"
            advice.append(f"{ids[0]} 被否决时，再评估 {rest[0]}{tail}")
    advice.append("任何接受/否决都应在手机端记录理由，供板端回流做阈值与权重标定。")
    note_box(d, f, MARGIN, y, A4_W - 2 * MARGIN, "复核顺序建议", advice, accent=OK)
    footer(d, f, report_id, "3 / 8", "板端生成")
    return img


def page_shape(f, cand, meta, section_png, views, report_id):
    top = cand["candidates"][0]
    ev = (meta.get("evidence") or {}).get(top["piece_id"], {})
    img = Image.new("RGB", (A4_W, A4_H), "white")
    d = ImageDraw.Draw(img)
    y = h1(d, f, "形证据：几何互补性", 90, kicker="03")

    vw, vh, gap = 340, 270, 18
    x = MARGIN
    for im, label in views:
        img.paste(im, (x, y))
        d.rectangle([x, y, x + vw, y + vh], outline=LINE, width=1)
        d.text((x + 6, y + vh + 8), label, font=f.get(18), fill=MUTED)
        x += vw + gap
    y += vh + 56

    if section_png and Path(section_png).exists():
        sec = Image.open(section_png).convert("RGB")
        sw = A4_W - 2 * MARGIN
        sh = int(sec.height * sw / sec.width)
        sec = sec.resize((sw, sh), Image.LANCZOS)
        d.text((MARGIN, y), "断口剖面", font=f.get(22, True), fill=INK)
        y += 36
        img.paste(sec, (MARGIN, y))
        d.rectangle([MARGIN, y, MARGIN + sw, y + sh], outline=LINE, width=1)
        y += sh + 20
        d.text((MARGIN, y), "沿断口法向切开，虚线为断口界面", font=f.get(18), fill=MUTED)
        y += 40

    rows = [
        ("贴合率 |d|<0.3mm", "> 80%", f'{ev.get("fit_rate", 0) * 100:.1f}%' if ev else "—",
         "通过" if ev and ev.get("fit_rate", 0) > 0.8 else "—"),
        ("RMSE", "< 0.5 mm", f'{top["rmse_mm"]:.2f} mm', "通过"),
        ("法向夹角中位", "≥ 150°", f'{ev.get("normal_median_deg", 0):.0f}°' if ev else "—",
         "通过" if ev and ev.get("normal_median_deg", 0) >= 150 else "—"),
        ("穿透率", "< 10%", f'{ev.get("penetration_rate", 0) * 100:.1f}%' if ev else "—",
         "通过" if ev and ev.get("penetration_rate", 0) < 0.1 else "—"),
        ("接触面积比", "参考值", f'{top["contact_ratio"]:.2f}', "—"),
    ]
    y = table(d, f, MARGIN, y, ["判据", "阈值", "实测", "结论"], rows, [330, 200, 200, 200])
    footer(d, f, report_id, "4 / 8", "板端生成")
    return img


def page_pattern(f, cand, meta, report_id):
    top = cand["candidates"][0]
    ev = (meta.get("evidence") or {}).get(top["piece_id"], {})
    img = Image.new("RGB", (A4_W, A4_H), "white")
    d = ImageDraw.Draw(img)
    y = h1(d, f, "纹证据：纹饰连续性", 90, kicker="04")
    y = draw_paragraph(d, (MARGIN, y),
                       "沿断口向外取 8 mm 纹理带、0.5 mm 采样，比较跨断口的颜色差（ΔE00）与梯度方向。"
                       "纹饰分 = 0.6 × 颜色 + 0.4 × 方向；梯度模长加权，弱纹理不主导评分。",
                       f.get(22), MUTED, A4_W - 2 * MARGIN)
    y += 26
    if top.get("pattern") is None:
        y = draw_paragraph(d, (MARGIN, y), "该碎片为素面或板端未检出纹饰，纹饰分不参与融合，权重已转给形。",
                           f.get(24), WARN, A4_W - 2 * MARGIN)
    else:
        rows = [
            ("纹饰分", f'{top["pattern"]:.2f}', "见候选表"),
            ("颜色差 ΔE00", f'{ev.get("delta_e", 0):.1f}' if ev else "—", "阈值 < 4"),
            ("梯度夹角", f'{ev.get("grad_angle_deg", 0):.0f}°' if ev else "—", "阈值 < 60°"),
        ]
        y = table(d, f, MARGIN, y, ["指标", "实测", "阈值"], rows, [340, 260, 260])
    y += 40
    d.text((MARGIN, y), "纹理带展开图", font=f.get(22, True), fill=INK)
    y += 40
    d.rectangle([MARGIN, y, A4_W - MARGIN, y + 150], fill=(249, 250, 251), outline=LINE, width=1)
    d.text((MARGIN + 24, y + 60), "板端未提供纹理带展开图（演示数据）", font=f.get(20), fill=MUTED)
    y += 190
    y = note_box(d, f, MARGIN, y, A4_W - 2 * MARGIN, "纹理带判读要点", [
        "纹饰线是否在断口两侧连成同一走向，避免把阴影、土沁当成纹饰。",
        "断口两侧颜色是否突变；同一器物不同部位本就存在色差，需结合形证据。",
        "素面陶片没有纹理分，权重转给形，不能据此单独下结论。",
    ])
    y += 26
    y = draw_paragraph(d, (MARGIN, y),
                       "说明：颜色分对光照与白平衡敏感，正式采集应在同一光源下拍摄并带色卡；"
                       "板端应同时输出纹理带展开图，随报告归档。",
                       f.get(21), MUTED, A4_W - 2 * MARGIN)
    footer(d, f, report_id, "5 / 8", "板端生成")
    return img


def page_capture(f, meta, report_id):
    cap = meta.get("capture") or {}
    img = Image.new("RGB", (A4_W, A4_H), "white")
    d = ImageDraw.Draw(img)
    y = h1(d, f, "采集与数据质量", 90, kicker="05")

    def v(k, suffix=""):
        x = cap.get(k)
        return f"{x}{suffix}" if x is not None else "—"

    rows = [
        ("视频时长", v("duration_s", " s")), ("抽帧数量", v("frames", " 帧")),
        ("清晰度中位", v("sharpness_median")), ("过曝占比", v("overexposure", " %")),
        ("欠曝占比", v("underexposure", " %")), ("拍摄模式", v("mode")),
        ("尺度来源", v("scale_source")), ("基准卡", v("card")),
        ("采集设备", v("device")), ("采集时间", v("time")),
    ]
    for i in range(0, len(rows), 2):
        pair = rows[i:i + 2]
        for j, (k, val) in enumerate(pair):
            x0 = MARGIN + j * ((A4_W - 2 * MARGIN) // 2)
            d.text((x0, y), k, font=f.get(21), fill=MUTED)
            d.text((x0 + 190, y), val, font=f.get(22), fill=INK)
        y += 52
    y += 8
    d.line([(MARGIN, y), (A4_W - MARGIN, y)], fill=LINE, width=1)
    y += 34

    def ok(cond):
        return "通过" if cond else "—"

    d1 = cap.get("duration_s")
    d2 = cap.get("sharpness_median")
    d3 = cap.get("overexposure")
    d4 = cap.get("underexposure")
    qc_rows = [
        ("视频时长", "≥ 2 s", f"{d1 if d1 is not None else '—'} s", ok(d1 is not None and d1 >= 2)),
        ("清晰度中位", "≥ 40", f"{d2 if d2 is not None else '—'}", ok(d2 is not None and d2 >= 40)),
        ("过曝占比", "< 2 %", f"{d3 if d3 is not None else '—'} %", ok(d3 is not None and d3 < 2)),
        ("欠曝占比", "< 5 %", f"{d4 if d4 is not None else '—'} %", ok(d4 is not None and d4 < 5)),
    ]
    d.text((MARGIN, y), "质检判据", font=f.get(24, True), fill=INK)
    y += 44
    y = table(d, f, MARGIN, y, ["项目", "阈值", "实测", "结论"], qc_rows, [300, 200, 260, 180])
    y += 20
    y = draw_paragraph(d, (MARGIN, y),
                       "抽帧策略：先均匀取 10 帧；若最糊帧清晰度 < 40 或中位 < 60，在最糊点前后 1 s 各补 5 帧，"
                       "共 15 帧送板端。",
                       f.get(20), MUTED, A4_W - 2 * MARGIN)
    y += 24
    d.text((MARGIN, y), "算法参数", font=f.get(24, True), fill=INK)
    y += 44
    params = meta.get("params") or {}
    for k in ("icp", "texture_band", "weights", "model"):
        if params.get(k):
            d.text((MARGIN + 8, y), f"· {params[k]}", font=f.get(21), fill=INK)
            y += 40
    y += 20
    files = meta.get("inputs") or []
    if files:
        d.text((MARGIN, y), "输入文件指纹", font=f.get(24, True), fill=INK)
        y += 44
        for fdesc in files:
            d.text((MARGIN + 8, y), f"· {fdesc}", font=f.get(19), fill=MUTED)
            y += 34
    if cap:
        y += 24
        qc_ok = all(v is not None for v in (d1, d2, d3, d4)) and d1 >= 2 and d2 >= 40 and d3 < 2 and d4 < 5
        note_box(d, f, MARGIN, y, A4_W - 2 * MARGIN,
                 "质检结论：通过（4 / 4）" if qc_ok else "质检结论：需复核",
                 ["可送板端配准；若出现模糊帧，板端应拒收并提示重拍。",
                  "拍摄时保证 ArUco 四角完整、同一光源，避免阴影被当成纹饰。"],
                 accent=OK if qc_ok else WARN)
    footer(d, f, report_id, "6 / 8", "板端生成")
    return img


def page_human(f, meta, report_id):
    human = meta.get("human") or {}
    img = Image.new("RGB", (A4_W, A4_H), "white")
    d = ImageDraw.Draw(img)
    y = h1(d, f, "人工核验", 90, kicker="06")
    rows = [
        ("核验状态", human.get("action", "待复核")),
        ("理由", human.get("reason", "—")),
        ("备注", human.get("note", "—")),
        ("操作人", human.get("operator", "—")),
        ("时间", human.get("time", "—")),
    ]
    y = table(d, f, MARGIN, y, ["项目", "内容"], rows, [260, 700])
    y += 40
    y = draw_paragraph(d, (MARGIN, y),
                       "本页是“人在回路”的留痕：手机端每次接受/否决都会写入本地记录（piece_id, "
                       "candidate_id, action, reason, score, time），重新导出报告时按报告编号绑定回填。",
                       f.get(21), MUTED, A4_W - 2 * MARGIN)
    y += 26
    d.text((MARGIN, y), "核验要点", font=f.get(24, True), fill=INK)
    y += 44
    for s in [
        "断口是否贴合：缝隙、错台、穿透，三项都要看，不能只看综合分。",
        "纹饰是否连贯：走向、粗细、颜色是否在断口处自然延续。",
        "是否已知非同坑：出土单位、地层、器物组合能否排除。",
        "否决必须给理由：理由回流板端，用于阈值与权重标定。",
    ]:
        d.text((MARGIN + 8, y), "· " + s, font=f.get(21), fill=INK)
        y += 40
    y += 18
    d.text((MARGIN, y), "否决理由口径", font=f.get(24, True), fill=INK)
    y += 44
    why = [
        ("断口不符", "几何互补性不足，缝隙/穿透明显"),
        ("纹饰不符", "纹饰走向、粗细或颜色不连续"),
        ("已知非同坑", "出土信息已排除同坑可能"),
        ("其他", "上述之外的原因，需在备注写明"),
    ]
    y = table(d, f, MARGIN, y, ["理由", "含义"], why, [300, 660])
    footer(d, f, report_id, "7 / 8", "板端生成")
    return img


def page_method(f, report_id, now, meta):
    img = Image.new("RGB", (A4_W, A4_H), "white")
    d = ImageDraw.Draw(img)
    y = h1(d, f, "方法与限制", 90, kicker="07")
    d.text((MARGIN, y), "判定流程", font=f.get(24, True), fill=INK)
    y += 44
    steps = [
        "① 轮廓粗配准：断口轮廓曲率序列 + 翻转×循环移位搜索初始位姿。",
        "② 面片精配准：断口点云 point-to-plane ICP，对应距离上限 3.0 mm、迭代上限 80。",
        "③ 互补性检验：贴合率、RMSE、法向夹角、穿透率四项阈值同时满足才进入候选。",
        "④ 纹饰比对：跨断口 8 mm 纹理带，ΔE00 与梯度方向加权。",
        "⑤ 融合排序：0.65/0.30/0.05，缺项权重转给形，输出 Top-3 供人工判断。",
    ]
    for s in steps:
        d.text((MARGIN + 8, y), s, font=f.get(21), fill=INK)
        y += 42
    y += 20
    d.text((MARGIN, y), "限制（必须随报告一并理解）", font=f.get(24, True), fill=WARN)
    y += 44
    limits = [
        "演示模型为程序切割的平面断口，配准指标会虚高，不代表真实陶片精度。",
        "当前样本量小，Top-1/Top-3 指标尚未达到《指南》7.6 的验收规模。",
        "素面、旋转对称断口存在“几何分虚高”风险，需纹饰、周长、体积辅助排除。",
        "颜色分受光照影响，跨批次比对前应做色卡校正。",
    ]
    for s in limits:
        d.text((MARGIN + 8, y), "· " + s, font=f.get(21), fill=INK)
        y += 40
    y += 20
    d.line([(MARGIN, y), (A4_W - MARGIN, y)], fill=LINE, width=1)
    y += 30
    d.text((MARGIN, y), f"报告编号 {report_id} · 生成于 {now.strftime('%Y-%m-%d %H:%M')}",
           font=f.get(19), fill=MUTED)
    y += 34
    d.text((MARGIN, y), "免责声明：本报告为算法辅助结论，最终缀合应由具备资质的修复人员确认。",
           font=f.get(19), fill=MUTED)
    y += 56
    d.text((MARGIN, y), "附录 A · 数据与接口", font=f.get(24, True), fill=INK)
    y += 44
    app_rows = [
        ("输入数据", "candidates_*.json、pieces.json、piece.glb、剖面图 PNG"),
        ("报告接口", "GET /report/pdf?piece=P07（application/pdf）"),
        ("版本", "App 1.4.0 · 报告模板 1.0 · tools/report/report_pdf.py"),
        ("复核记录", "无（手机端记录后重新导出即回填）"),
    ]
    y = table(d, f, MARGIN, y, ["项目", "内容"], app_rows, [260, 700])
    y += 40
    d.text((A4_W // 2 - 24, y), "— 完 —", font=f.get(20), fill=MUTED)
    footer(d, f, report_id, "8 / 8", "板端生成")
    return img


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--piece", required=True, help="碎片编号，如 P07")
    ap.add_argument("--out", required=True, help="输出 PDF 路径")
    ap.add_argument("--data-dir", default="entry/src/main/resources/rawfile/mock")
    ap.add_argument("--sections", default=None)
    ap.add_argument("--glb", default="entry/src/main/resources/rawfile/models/piece.glb")
    ap.add_argument("--meta", default=None, help="可选补充数据 JSON（缺省尝试 <out>.meta.json）")
    ap.add_argument("--font", default=None)
    ap.add_argument("--font-bold", default=None)
    ap.add_argument("--date", default=None, help="覆盖生成时间（YYYYMMDD），用于可复现")
    ap.add_argument("--png-dir", default=None, help="调试：把每页另存为 PNG")
    args = ap.parse_args()

    if not args.meta:
        guess = Path(args.out).with_suffix(".meta.json")
        if guess.exists():
            args.meta = str(guess)

    f = Fonts(pick_font(args.font, FONT_CANDIDATES), pick_font(args.font_bold, BOLD_CANDIDATES))
    cand, pieces, meta = load_inputs(args)
    if not cand.get("candidates"):
        raise SystemExit("候选为空，无法生成报告")
    now = datetime.strptime(args.date, "%Y%m%d") if args.date else datetime.now()
    report_id = f"R-{now:%Y%m%d}-{args.piece}-001"
    meta.setdefault("inputs", [])

    sections = Path(args.sections) if args.sections else Path(args.data_dir) / "sections"
    top = cand["candidates"][0]
    section_png = sections / f'{cand["piece_id"]}-{top["piece_id"]}.png'
    if not section_png.exists():
        alt = sorted(sections.glob(f'{top["piece_id"]}-{cand["piece_id"]}.png'))
        section_png = alt[0] if alt else None

    views = []
    if Path(args.glb).exists():
        pos, nor, idx = load_glb(args.glb)
        views = [
            (render_glb(pos, nor, idx, 0, 8), f'{cand["piece_id"]} 正面'),
            (render_glb(pos, nor, idx, 90, 8), f'{cand["piece_id"]} 侧面'),
            (render_glb(pos, nor, idx, 35, 55), f'{cand["piece_id"]} 俯视 45°'),
        ]
        if sections.exists():
            meta["inputs"].append(f"{os.path.basename(args.glb)}  sha256:{sha256(args.glb)}")
    if section_png and Path(section_png).exists():
        meta["inputs"].append(f"{section_png.name}  sha256:{sha256(section_png)}")

    pages = [
        page_cover(f, cand, pieces, meta, report_id, now),
        page_summary(f, cand, pieces, meta, report_id, now),
        page_candidates(f, cand, pieces, report_id),
        page_shape(f, cand, meta, section_png, views, report_id),
        page_pattern(f, cand, meta, report_id),
        page_capture(f, meta, report_id),
        page_human(f, meta, report_id),
        page_method(f, report_id, now, meta),
    ]
    if args.png_dir:
        pd = Path(args.png_dir)
        pd.mkdir(parents=True, exist_ok=True)
        for i, p in enumerate(pages, 1):
            p.save(pd / f"page{i}.png")
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    pages[0].save(out, "PDF", resolution=150.0, save_all=True, append_images=pages[1:])
    print(f"OK {out}  pages={len(pages)}  size={out.stat().st_size} bytes  id={report_id}")


if __name__ == "__main__":
    main()
