#!/usr/bin/env python
"""
8.5 板端五个接口 —— 只用标准库（板子上装 Flask 是多余的风险）。

  POST /piece/upload   multipart: P03.glb + meta.json
  POST /quality        JSON {"piece_id"} 或 multipart 传 raw.mp4
  POST /fracture       JSON {"piece_id","auto":true}
  POST /match          JSON {"piece_id","topk":3,"mode":"single|pair|library",
                          "candidate_id":"P07","library_pieces":["P01","P03"]}
  GET  /report?piece_id=P03

每个响应都带 stage_ms（8.6 的分段计时），超预算直接在日志里标红。
"""
import os
import json
import mimetypes
import re
import shutil
import subprocess
import sys
import tempfile
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlparse

import cv2
import numpy as np

PROJECT = Path(__file__).resolve().parents[2]
DATA = Path(os.environ.get("SHIZHUI_DATA_DIR", str(PROJECT / "data")))
CODE = PROJECT / "code"
PY = sys.executable

# 8.6 的预算表（毫秒）
BUDGET_MS = {"quality": 2000, "fracture": 3000, "match": 30000}

# 板端版本（引导页 GET /version 显示）
VERSION = "0.4.1"
# 缀合建议书生成器（移植自 ShizhuiApp/tools/report/report_pdf.py，只依赖 numpy + PIL）
REPORT_PDF = CODE / "report" / "report_pdf.py"
STARTED_AT = time.strftime("%Y-%m-%d %H:%M:%S")


def now():
    return time.perf_counter()


def parse_multipart(body: bytes, boundary: bytes):
    """极简 multipart 解析：只取 name="..." 的字段和 filename="..." 的文件"""
    out, files = {}, {}
    for part in body.split(b"--" + boundary):
        if b"\r\n\r\n" not in part:
            continue
        head, _, data = part.partition(b"\r\n\r\n")
        data = data.rstrip(b"\r\n")
        fn = re.search(rb'filename="([^"]*)"', head)
        nm = re.search(rb'name="([^"]*)"', head)
        if fn and fn.group(1):
            files[(nm.group(1).decode() if nm else fn.group(1).decode())] = fn.group(1).decode()
            out[fn.group(1).decode()] = data
        elif nm:
            out[nm.group(1).decode()] = data.decode("utf-8", "replace")
    return out, files


def qc_piece(piece: str):
    """4.2 的质检门禁里能在无标记情况下算的那几条"""
    d = DATA / "00_raw" / piece
    vid = d / "raw.mp4"
    if not vid.is_file():
        return {"pass": False, "reason": "no raw.mp4", "suggestion": "先上传视频"}
    cap = cv2.VideoCapture(str(vid))
    n = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
    fps = cap.get(cv2.CAP_PROP_FPS) or 30.0
    sharp, over, under = [], [], []
    # 8.6 优化：顺序 grab，只对需要的帧做 retrieve。
    # 原来用 cap.set(POS_FRAMES, i) 定位，每次都要从文件头解码到第 i 帧，
    # 40 次采样等于把整段视频解 40 遍——板上实测 12.3 s，预算只有 2 s。
    step = max(1, n // 40)
    i = 0
    while True:
        if not cap.grab():
            break
        if i % step == 0:
            ok, img = cap.retrieve()
            if not ok:
                break
            g = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
            sharp.append(float(cv2.Laplacian(g, cv2.CV_64F).var()))
            over.append(float((g > 250).mean()))
            under.append(float((g < 20).mean()))
        i += 1
    cap.release()
    if not sharp:
        return {"pass": False, "reason": "cannot decode", "suggestion": "换个编码重导"}
    med = float(np.median(sharp))
    ov, un = float(np.median(over)), float(np.median(under))
    fail = None
    if med < 100:
        fail = ("blur", "手抖了，慢一点再拍一次")
    elif ov >= 0.02:
        fail = ("overexposed", "光太强了，换个位置")
    elif un >= 0.05:
        fail = ("underexposed", "太暗了，开个灯")
    return {
        "pass": fail is None,
        "reason": None if fail is None else fail[0],
        "suggestion": None if fail is None else fail[1],
        "n_frames": n, "fps": round(fps, 1),
        "metrics": {"lap_var_median": round(med, 1),
                    "overexp_ratio": round(ov, 4), "underexp_ratio": round(un, 4)},
    }


def run_cli(args, timeout=300, env_extra=None):
    t = now()
    env = os.environ.copy()
    if env_extra:
        env.update(env_extra)
    p = subprocess.run([PY] + [str(a) for a in args], capture_output=True,
                       text=True, encoding="utf-8", errors="replace",
                       timeout=timeout, env=env)
    return {"rc": p.returncode, "ms": int((now() - t) * 1000),
            "stdout": p.stdout[-2000:], "stderr": p.stderr[-2000:]}



def estimate_iou(piece):
    """iou_est：断口面片落在「拟合平面 ±0.3 mm 带」内的面积占比。

    App 的 FractureResult 要求这个字段（JobPage 里直接 .toFixed(2)），
    缺了会抛异常。它表达的是「提取出的断口有多像一个平面断口」，
    对真值 IoU 是个代理量（真 IoU 需要真值网格，板上没有）。
    """
    import trimesh
    d = DATA / "30_fracture" / piece
    mask_p = d / "fracture_mask.npy"
    m_p = DATA / "20_mesh" / f"{piece}.glb"
    if not (mask_p.is_file() and m_p.is_file()):
        return None
    try:
        mask = np.load(mask_p)
        m = trimesh.load(str(m_p), process=False)
        if isinstance(m, trimesh.Scene):
            m = m.to_geometry() if hasattr(m, "to_geometry") else m.dump(concatenate=True)
        V = np.asarray(m.vertices, float)
        F = np.asarray(m.faces, np.int64)
        sel = F[mask]
        if len(sel) < 4:
            return None
        tri = V[sel]
        cr = np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0])
        area = 0.5 * np.linalg.norm(cr, axis=1)
        cen = tri.mean(axis=1)
        c0 = cen.mean(0)
        _, _, vt = np.linalg.svd(cen - c0)
        n0 = vt[2]
        dist = np.abs((cen - c0) @ n0)
        # 带宽要跟网格分辨率走：粗网格（1 万面）的面片自身就有 ±0.9mm 起伏，
        # 固定 0.3mm 量出来的是网格粗糙度而不是平面度（实测 T02A 只有 0.19，
        # 而同为平面断口的 5 万面 T01 是 0.997）。取 max(0.5, 2×中位边长)。
        e = np.linalg.norm(tri[:, 1] - tri[:, 0], axis=1)
        band = float(max(0.5, 2.0 * np.median(e)))
        return float(area[dist < band].sum() / max(area.sum(), 1e-9))
    except Exception:
        return None


class Handler(BaseHTTPRequestHandler):
    server_version = "shizhui/1.0"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    # ---------------- 工具 ----------------
    def _json(self, obj, code=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, X-Job-Id")
        self.end_headers()

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def _payload(self):
        raw = self._body()
        ctype = self.headers.get("Content-Type", "")
        if "multipart/form-data" in ctype:
            m = re.search(r"boundary=(.+)$", ctype)
            if not m:
                return {}, {}, raw
            fields, files = parse_multipart(raw, m.group(1).strip('"').encode())
            return fields, files, raw
        if raw:
            try:
                return json.loads(raw.decode("utf-8")), {}, raw
            except Exception:
                pass
        return {}, {}, raw

    def _stage(self, name, t0, extra=None):
        ms = int((now() - t0) * 1000)
        over = ms > BUDGET_MS.get(name, 10 ** 9)
        if over:
            sys.stderr.write(f"!! {name} {ms}ms 超预算 {BUDGET_MS.get(name)}ms\n")
        return ms

    # ---------------- POST ----------------
    def do_POST(self):
        path = urlparse(self.path).path
        try:
            if path == "/piece/upload":
                return self.h_piece_upload()
            if path == "/quality":
                return self.h_quality()
            if path == "/fracture":
                return self.h_fracture()
            if path == "/match":
                return self.h_match()
            self._json({"error": "not found", "path": path}, 404)
        except Exception:
            self._json({"error": "exception", "trace": traceback.format_exc()[-1500:]}, 500)

    def do_GET(self):
        u = urlparse(self.path)
        if u.path == "/state":
            return self.h_state()
        if u.path == "/report":
            q = parse_qs(u.query)
            pid = (q.get("piece_id") or [""])[0]
            f = DATA / "50_out" / f"candidates_{pid}.json"
            if not f.is_file():
                return self._json({"error": "no candidates", "piece_id": pid}, 404)
            return self._json(json.loads(f.read_text(encoding="utf-8")))
        if u.path == "/report/pdf":
            q = parse_qs(u.query)
            pid = (q.get("piece_id") or [""])[0]
            fresh = (q.get("fresh") or ["0"])[0] in ("1", "true", "yes")
            return self.h_report_pdf(pid, fresh)
        if u.path == "/version":
            return self._json(self.h_version())
        if u.path.startswith("/assets/"):
            # App 请求 {baseUrl}/assets/{section_img}，section_img 形如
            # "40_match/P03-P07/section.png"，是相对 data/ 的路径
            rel = unquote(u.path[len("/assets/"):])
            return self._file(DATA / rel)
        if u.path == "/health":
            return self._json({"ok": True, "time": time.strftime("%Y-%m-%d %H:%M:%S")})
        self._json({"error": "not found"}, 404)

    def h_state(self):
        """GET /state：列出板端 data/50_out 里的真实匹配结果，供电脑端 /api/state 与 3D 预览读取"""
        out_dir = DATA / "50_out"
        pieces = []
        try:
            files = sorted(out_dir.glob("candidates_*.json"),
                           key=lambda p: p.stat().st_mtime, reverse=True)
        except Exception:
            files = []
        for f in files:
            try:
                doc = json.loads(f.read_text(encoding="utf-8"))
            except Exception:
                continue
            pid = str(doc.get("piece_id") or f.stem[len("candidates_"):])
            name = pid
            meta_path = DATA / "00_raw" / pid / "meta.json"
            if meta_path.is_file():
                try:
                    meta = json.loads(meta_path.read_text(encoding="utf-8"))
                    name = str(meta.get("name") or meta.get("piece_name") or pid)
                except Exception:
                    pass
            mesh = DATA / "20_mesh" / f"{pid}.glb"
            pieces.append({
                "id": pid,
                "name": name,
                "candidates": doc.get("candidates") or [],
                "generated_at": doc.get("generated_at") or time.strftime("%Y-%m-%d %H:%M:%S"),
                "elapsed_ms": doc.get("elapsed_ms") or 0,
                "mode": doc.get("mode") or "",
                "library_id": doc.get("library_id") or "",
                "library_name": doc.get("library_name") or "",
                "notice": "",
                "mesh": f"assets/20_mesh/{pid}.glb" if mesh.is_file() else "",
            })
        return self._json({
            "name": "shizhui-board",
            "version": VERSION,
            "pieces": pieces,
            "server_time": time.strftime("%Y-%m-%d %H:%M:%S"),
        })

    # ---------------- 静态文件 / 版本 / 建议书 ----------------
    def _file(self, path: Path):
        """把 data/ 下的文件发出去（带目录穿越保护）"""
        try:
            p = Path(path).resolve()
            base = DATA.resolve()
            if base not in p.parents and p != base:
                return self._json({"error": "forbidden"}, 403)
            if not p.is_file():
                return self._json({"error": "not found", "path": str(path)}, 404)
            data = p.read_bytes()
        except Exception:
            return self._json({"error": "read failed", "trace": traceback.format_exc()[-400:]}, 500)
        ctype = mimetypes.guess_type(p.name)[0] or "application/octet-stream"
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(data)

    def h_version(self):
        import platform
        return {
            "name": "shizhui-board",
            "version": VERSION,
            "python": platform.python_version(),
            "machine": platform.machine(),
            "pid": os.getpid(),
            "started": STARTED_AT,
            "modes": ["single", "pair", "library"],
            "data_dir": str(DATA),
        }

    def h_report_pdf(self, pid, fresh):
        """GET /report/pdf?piece_id=P03[&fresh=1]

        复用 ShizhuiApp 的 report_pdf.py（numpy + PIL，无其它依赖）。
        它要的输入是：data-dir 下有 candidates_<片>.json、sections/ 下有
        <主片>-<候选>.png 的**扁平**目录；我们的是 40_match/<a>-<b>/section.png，
        所以先在一个临时目录里搭出它的布局。
        """
        if not pid:
            return self._json({"error": "need piece_id"}, 400)
        out = DATA / "50_out" / f"report_{pid}.pdf"
        if out.is_file() and not fresh:
            return self._file(out)
        cand = DATA / "50_out" / f"candidates_{pid}.json"
        if not cand.is_file():
            return self._json({"error": "no candidates", "piece_id": pid}, 404)
        if not REPORT_PDF.is_file():
            return self._json({"error": "report_pdf.py 缺失", "path": str(REPORT_PDF)}, 500)

        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            (stage / "sections").mkdir(parents=True, exist_ok=True)
            shutil.copyfile(cand, stage / cand.name)
            try:
                doc = json.loads(cand.read_text(encoding="utf-8"))
            except Exception:
                doc = {}
            for c in doc.get("candidates", []):
                rel = c.get("section_img")
                if not rel:
                    continue
                src = DATA / rel
                if src.is_file():
                    shutil.copyfile(src, stage / "sections" / f"{pid}-{c['piece_id']}.png")
            cmd = [PY, str(REPORT_PDF), "--piece", pid, "--out", str(out),
                   "--data-dir", str(stage), "--sections", str(stage / "sections")]
            glb = DATA / "20_mesh" / f"{pid}.glb"
            if glb.is_file():
                cmd += ["--glb", str(glb)]

            # report_pdf.py 的补充数据（--meta）：
            #   evidence  三项证据的原始数值（判据表要它才不是 "—"）
            #   params    算法参数（第 6 页）
            #   inputs    输入文件指纹（第 6 页）
            #   capture   采集信息（第 5 页，有 00_raw/<片>/meta.json 才填）
            import hashlib
            ev = {}
            for c in doc.get("candidates", []):
                ev[c["piece_id"]] = {
                    "fit_rate": c.get("contact_ratio"),
                    "normal_median_deg": c.get("normal_deg"),
                    "penetration_rate": c.get("penetration"),
                }
            w = doc.get("weights") or {}
            meta = {"evidence": ev, "params": {
                "icp": "断口面片 point-to-plane ICP（8k 降采样，80 次迭代）",
                "texture_band": "纹饰带 CIEDE2000 色差，带宽 12 mm",
                "weights": "w_shape=%s / w_pattern=%s / w_text=%s" % (
                    w.get("shape"), w.get("pattern"), w.get("text")),
                "model": "断口分割：曲率 0.035 + 法向突变 0.35；平面生长 0.6 mm / 25°",
            }}
            # 注意：生成器自己会把 glb 和主剖面图追加进 inputs，
            # 这里只补它不知道的两个文件，否则会重复。
            ins = []
            for p in [cand, DATA / "30_fracture" / pid / "fracture.ply"]:
                if p.is_file():
                    ins.append("%s  sha256:%s" % (
                        p.name, hashlib.sha256(p.read_bytes()).hexdigest()[:16]))
            if ins:
                meta["inputs"] = ins
            cm = DATA / "00_raw" / pid / "meta.json"
            if cm.is_file():
                try:
                    c0 = json.loads(cm.read_text(encoding="utf-8"))
                    q0 = c0.get("quality") or {}
                    cap = {
                        "frames": c0.get("n_frames"),
                        "sharpness_median": q0.get("lap_var_median"),
                        "mode": c0.get("capture_mode"),
                        "scale_source": c0.get("scale_source"),
                        "card": c0.get("card_version"),
                        "time": c0.get("shot_date"),
                    }
                    if q0.get("overexp_ratio") is not None:
                        cap["overexposure"] = round(q0["overexp_ratio"] * 100, 2)
                    if q0.get("underexp_ratio") is not None:
                        cap["underexposure"] = round(q0["underexp_ratio"] * 100, 2)
                    meta["capture"] = cap
                except Exception:
                    pass
            mp = stage / "meta.json"
            mp.write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")
            cmd += ["--meta", str(mp)]

            try:
                p = subprocess.run(cmd, capture_output=True, text=True,
                                   encoding="utf-8", errors="replace", timeout=300)
            except subprocess.TimeoutExpired:
                return self._json({"error": "pdf timeout"}, 504)
            if not out.is_file():
                return self._json({"error": "pdf failed",
                                   "stderr": (p.stderr or "")[-1200:],
                                   "stdout": (p.stdout or "")[-400:]}, 500)
        return self._file(out)


    # ---------------- 各接口 ----------------
    def h_piece_upload(self):
        t0 = now()
        fields, files, raw = self._payload()
        pid = fields.get("piece_id") or fields.get("id")
        got = []
        if pid and files:
            raw_dir = DATA / "00_raw" / pid
            mesh_dir = DATA / "20_mesh"
            for part, fn in files.items():
                data = fields.get(fn)
                if not isinstance(data, bytes):
                    continue
                # 网格必须落在 20_mesh/<片号>.glb，否则 /fracture 找不到
                if str(part).lower().endswith(".glb") or Path(fn).suffix.lower() == ".glb":
                    mesh_dir.mkdir(parents=True, exist_ok=True)
                    (mesh_dir / f"{pid}.glb").write_bytes(data)
                    got.append(f"20_mesh/{pid}.glb")
                elif Path(fn).suffix.lower() == ".ply" and "dense" in (str(part) + Path(fn).name).lower():
                    # 可选：电脑端重建后的带色点云，供板端纹饰匹配使用
                    rec_dir = DATA / "10_recon" / pid
                    rec_dir.mkdir(parents=True, exist_ok=True)
                    (rec_dir / f"{pid}_dense.ply").write_bytes(data)
                    got.append(f"10_recon/{pid}/{pid}_dense.ply")
                else:
                    raw_dir.mkdir(parents=True, exist_ok=True)
                    (raw_dir / Path(fn).name).write_bytes(data)
                    got.append(f"00_raw/{pid}/{Path(fn).name}")
        self._json({"piece_id": pid, "ok": bool(got), "saved": got,
                    "stage_ms": {"upload": self._stage("upload", t0)}})

    def h_quality(self):
        t0 = now()
        fields, files, _ = self._payload()
        pid = fields.get("piece_id") or "P99"
        # App 传的是 multipart：piece_id + raw.mp4(+card.jpg)。
        # parse_multipart 把文件内容存在「文件名」键下、把部件名记在 files 里，
        # 所以不能按 "raw.mp4" in fields 判断——之前的写法导致文件根本没落盘。
        saved = []
        d = DATA / "00_raw" / pid
        for part, fn in (files or {}).items():
            data = fields.get(fn)
            if not isinstance(data, bytes):
                continue
            d.mkdir(parents=True, exist_ok=True)
            target = "raw.mp4" if str(part).lower().endswith(".mp4") else Path(fn).name
            (d / target).write_bytes(data)
            saved.append(target)
        if not pid:
            return self._json({"error": "need piece_id"}, 400)
        r = qc_piece(pid)
        r["piece_id"] = pid
        if saved:
            r["saved"] = saved
        r["stage_ms"] = {"quality": self._stage("quality", t0)}
        self._json(r)

    def h_fracture(self):
        t0 = now()
        fields, _, _ = self._payload()
        pid = fields.get("piece_id")
        if not pid:
            return self._json({"error": "need piece_id"}, 400)
        r = run_cli([CODE / "fracture" / "fracture.py", pid, "all"],
                env_extra={"SHIZHUI_SKIP_LABEL": "1"})
        ok = r["rc"] == 0
        out = {"piece_id": pid, "ok": ok}
        f = DATA / "30_fracture" / pid / "features.json"
        if ok and f.is_file():
            fe = json.loads(f.read_text(encoding="utf-8"))
            out.update({"fracture_area_mm2": fe.get("area_mm2"),
                        "perimeter_mm": fe.get("perimeter_mm"),
                        "boundary_points": 256,
                        "path": str(f.parent)})
            # App 的 FractureResult 要求 iou_est（JobPage 直接 .toFixed(2)），
            # 缺了会抛异常，所以这里必须给一个数值
            iou = estimate_iou(pid)
            out["iou_est"] = round(iou, 3) if iou is not None else 0.0
        out["stage_ms"] = {"fracture": self._stage("fracture", t0)}
        if not ok:
            out["stderr"] = r["stderr"]
        self._json(out, 200 if ok else 500)

    def h_match(self):
        t0 = now()
        fields, _, _ = self._payload()
        pid = fields.get("piece_id")
        topk = int(fields.get("topk", 3) or 3)
        mode = str(fields.get("mode") or "single").strip().lower()
        if mode not in ("single", "pair", "library"):
            mode = "single"
        candidate = str(fields.get("candidate_id") or fields.get("candidate") or "").strip()
        lib_id = str(fields.get("library_id") or "").strip()
        raw_pieces = fields.get("library_pieces") or fields.get("include") or []
        if isinstance(raw_pieces, str):
            try:
                parsed = json.loads(raw_pieces)
                raw_pieces = parsed if isinstance(parsed, list) else raw_pieces.split(",")
            except Exception:
                raw_pieces = raw_pieces.split(",")
        pieces = [str(x).strip() for x in (raw_pieces or []) if str(x).strip()]
        if not pid:
            return self._json({"error": "need piece_id"}, 400)
        if mode == "pair":
            if not candidate:
                return self._json({"error": "pair mode needs candidate_id"}, 400)
            if candidate == pid:
                return self._json({"error": "candidate_id can not be the same piece"}, 400)
            pieces = [candidate]
        elif mode == "library":
            if not pieces:
                return self._json({"error": "library mode needs library_pieces"}, 400)
        else:
            candidate = ""
            pieces = []
        cmd = [CODE / "match" / "rank.py", pid, "--topk", topk, "--quiet", "--mode", mode]
        if mode == "pair":
            cmd += ["--candidate", candidate]
        elif mode == "library":
            cmd += ["--include", ",".join(pieces)]
        if lib_id:
            cmd += ["--library-id", lib_id]
        # 每次匹配都刷新报告缓存，避免返回旧的 PDF
        r = run_cli(cmd, env_extra={"SHIZHUI_DATA_DIR": str(DATA)})
        f = DATA / "50_out" / f"candidates_{pid}.json"
        if r["rc"] != 0 or not f.is_file():
            return self._json({"piece_id": pid, "ok": False, "stderr": r["stderr"],
                               "stage_ms": {"match": self._stage("match", t0)}}, 500)
        # 匹配结果已更新：旧的缓和建议书必须失效，否则下一次 /report/pdf 会返回旧候选
        try:
            old_report = DATA / "50_out" / f"report_{pid}.pdf"
            if old_report.is_file():
                old_report.unlink()
        except Exception:
            pass
        doc = json.loads(f.read_text(encoding="utf-8"))
        cands = [{"rank": c["rank"], "piece_id": c["piece_id"], "score": c["score"],
                  "shape": c["shape"], "pattern": c["pattern"], "text": c["text"],
                  "rmse_mm": c["rmse_mm"], "contact_ratio": c["contact_ratio"],
                  "section_img": c["section_img"],
                  "pattern_detail": c.get("pattern_detail"),
                  "penetration": c.get("penetration"),
                  "normal_deg": c.get("normal_deg"),
                  "pair_glb": c.get("pair_glb"),
                  "T": c.get("T"),
                  # 板端扩展字段：App 用它们把「匹配强度」和「方向唯一性」分开显示
                  # （圆断口的 score 会被歧义折半，score_raw 才是贴合强度）
                  "score_raw": c.get("score_raw"),
                  "ambiguous": c.get("ambiguous"),
                  "boundary_contact": c.get("boundary_contact"),
                  "accepted": c.get("accepted")} for c in doc["candidates"]]
        self._json({"piece_id": pid, "candidates": cands, "mode": mode,
                    "library_id": lib_id, "candidate_id": candidate or None,
                    "elapsed_ms": doc["elapsed_ms"],
                    "stage_ms": {"match": self._stage("match", t0)}})


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
    srv = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    print(f"shizhui board api on http://0.0.0.0:{port}")
    print("  POST /piece/upload  /quality  /fracture  /match     GET /report?piece_id=  /state")
    srv.serve_forever()


if __name__ == "__main__":
    main()
