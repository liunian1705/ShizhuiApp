# 板端算法（并入 ShizhuiApp）

本目录是队友编写的板端算法代码，已按“电脑重建 + 板端分析 + 电脑端实时展示”的架构并入 App 仓库：

```
手机 App
  │  ① POST /quality（视频 + 基准卡）
  │  ② POST /piece/upload（GLB + meta + 可选 dense.ply）
  │  ③ POST /fracture
  │  ④ POST /match（single / pair / library）
  │  ⑤ GET  /report/pdf
  ▼
电脑桥接服务 tools/mock-server.js（端口 8090）
  ├─ 若上传的是真实视频：调用 board/code/recon 在电脑上做 COLMAP 重建（需要 COLMAP + Open3D）
  ├─ 把模型/请求转发给板端算法服务（默认 http://127.0.0.1:8080）
  ├─ 把两片拼合 GLB、剖面图代理给大屏（/3d、/live）
  └─ SSE /events 把每一步分析数据实时推给电脑端
                   │
                   ▼
板端算法服务 board/code/match/server.py（RK3588，端口 8080）
  ├─ 质检、上传、断口分割、匹配、报告
  ├─ 匹配层支持：single 全库 / pair 双片互拼 / library 指定碎片库
  └─ 输出候选 pair_glb（两片对齐后的 GLB）与 T（变换矩阵）
```

## 1. 目录

- `code/recon/`：电脑端重建（`recon.py` 调用 COLMAP CLI，`mesh_piece.py` 用 Open3D 做泊松网格并导出 GLB，`aruco_scale.py` 从稀疏模型和 ArUco 卡片估计尺度）
- `code/fracture/`：断口分割（`fracture.py`，trimesh + numpy，CPU 可跑）
- `code/match/`：匹配算法（`rank.py`、`shape_match.py`、`pattern_match.py`、`server.py`）
- `code/report/`：PDF 建议书生成（`report_pdf.py`，numpy + Pillow）
- `data/`：运行时数据（不入库）；目录约定：
  - `00_raw/<片号>/raw.mp4`、`card.jpg`、`meta.json`
  - `10_recon/<片号>/...`、`20_mesh/<片号>.glb`
  - `30_fracture/<片号>/fracture.ply`、`boundary.json`、`features.json`
  - `40_match/<片号>-<候选>/section.png`、`pair.glb`、`T.npy`
  - `50_out/candidates_<片号>.json`、`report_<片号>.pdf`
- `README_ORIGINAL.md`：队友原始说明（保留备查）

所有脚本都支持 `SHIZHUI_DATA_DIR` 环境变量覆盖 `data/` 路径，桥接服务用它把电脑端和板端的数据目录隔开。

## 2. 依赖

板端（RK3588，CPU 跑）：

```bash
pip install -r board/requirements-board.txt
# numpy scipy opencv-python trimesh Pillow
```

电脑端（需要 COLMAP + CUDA，板端不装 Open3D）：

```bash
pip install -r board/requirements-pc.txt
# 另需安装 COLMAP（设置环境变量 COLMAP_EXE 指向 colmap 可执行文件；
# 默认探测 <仓库上级>/tools/colmap-3.13.0/bin/colmap.exe）
```

> 电脑端重建依赖 COLMAP 的 `feature_extractor / exhaustive_matcher / mapper / image_undistorter /
> patch_match_stereo / stereo_fusion`，需带 CUDA；重建还会在 `all` 末尾运行 ArUco 尺度标定
> （`scale.json`，字段 `scale_mm_per_unit`），没有识别到 40mm 基准卡会失败。
> **桥接的真实链路不再回退 App 上传的 GLB**：电脑缺少 COLMAP/Open3D 或重建失败时会直接报错，
> 不会再出现「占位模型也能跑通接口」的情况。
> 不会让流程失败；`SHIZHUI_RECON=require` 时重建失败会直接报错。

## 3. 启动

### 3.1 板端服务（在 RK3588 上）

```bash
python board/code/match/server.py 8080
# 或 tools/start-board-server.bat（Windows 调试时）
curl http://127.0.0.1:8080/version
```

### 3.2 电脑桥接 + 大屏（在电脑上）

```powershell
# 板端地址（默认 8080）
$env:BOARD_URL = 'http://127.0.0.1:8080'
# auto/require：尝试电脑重建，失败即报错（不再回退 App 占位 GLB）；off：跳过重建（仅用于 Web 端占位联调，App 上传会失败）
$env:SHIZHUI_RECON = 'auto'
node tools/mock-server.js 8090
```

浏览器打开 `http://localhost:8090/live`（实时监测大屏）或 `http://localhost:8090/3d`（3D 预览）。
手机 App 的板端地址填 **电脑的局域网 IP:8090**（实时监测/桥接模式），或直接填板端 IP:8080（不经过电脑大屏）。

> 注意：电脑大屏的实时数据来自桥接服务；如果手机直连板端 8080，电脑端 /live 收不到数据。
> 要实时展示，请让手机连桥接服务（8090），由电脑转发给板端。

### 3.3 双模式（在 App 的「任务流」页选择）

- **双片互拼（pair）**：选择两段视频（P03 × P07 等），分别质检、上传、断口分析，然后
  `POST /match {piece_id, mode:"pair", candidate_id, topk}`，板端只对这两片做匹配并给出拼合结果。
- **库内比对（library）**：先在电脑桥接或 App「我的数据库」里导入多个碎片 GLB 并命名数据库；
  手机只拍一段新视频，选择目标数据库后执行 `POST /match {piece_id, mode:"library", library_id,
  library_pieces:[...], topk}`，板端只在传入的库碎片集合里匹配。
- **single**（旧接口兼容）：全库单次查询。

桥接服务里库导入的 GLB 会同步到板端 `/piece/upload` + `/fracture`，之后板端库内比对才能命中。

## 4. 接口约定（对齐 App）

| 接口 | 说明 |
|---|---|
| `GET /version` | `{version, name, modes, data_dir}` |
| `GET /health` | 存活检查 |
| `POST /quality` | multipart：`piece_id`(可选)、`raw.mp4`、`card.jpg`；返回 `{pass, reason, suggestion, n_frames, metrics}` |
| `POST /piece/upload` | multipart：`piece_id`(可选)、`model`(GLB)、`meta.json`、可选 `dense.ply`；返回 `{ok, piece_id}` |
| `POST /fracture` | JSON `{piece_id, auto}`；返回 `{piece_id, fracture_area_mm2, iou_est, boundary_points, path}` |
| `POST /match` | JSON `{piece_id, topk, mode?: "single"|"pair"|"library", candidate_id?, library_id?, library_pieces?}`；返回 `{piece_id, candidates:[...], mode, library_id, candidate_id, elapsed_ms}`；候选含 `score/prob... pair_glb/T/pattern_detail/penetration/normal_deg` 等 |
| `GET /report/pdf?piece_id=&fresh=1` | `application/pdf` |
| `GET /assets/<相对 data 的路径>` | 剖面图 / pair.glb（`40_match/<A>-<B>/...`） |
| `GET /report?piece_id=` | 候选摘要 JSON |

支持 `X-Job-Id` 请求头（App 的任务流会把多步/多片归入同一场实时任务）。桥接服务额外提供：

- `GET /events`（SSE，实时推送 `{live, history}`）
- `GET /api/live`（实时任务快照）
- `GET /libraries`、`POST /libraries`、`POST /libraries/<id>/rename`、`DELETE /libraries/<id>`、
  `POST /libraries/<id>/pieces`、`DELETE /libraries/<id>/pieces/<piece_id>`（电脑端数据库管理，仅桥接/演示模式）

## 5. 已知限制

- 板端质检不做 ArUco 尺度检测与覆盖率检查（原算法只做清晰度/过曝/欠曝/帧数）；尺度依赖电脑重建阶段。
- 板端不跑 COLMAP，不直接从视频重建网格；上传 GLB 质量决定匹配精度。
- 匹配算法中的 `texture`（纹饰）只在一维断口方向比较，未做完整 60° 方向一致性；无纹饰或缺少
  `10_recon/<片号>/<片号>_dense.ply` 颜色点云时 pattern 为 null，权重转给形证据。
- 手机端结果页会按板端返回的 `pair_glb` 从 `/assets/40_match/...` 下载真实拼合 GLB 到应用沙盒后加载；
  没有拼合 GLB 时显示 `/assets/20_mesh/<片号>.glb` 真实重建单片，不再用内置示例模型冒充真实结果。
- 电脑重建需要 COLMAP + Open3D + CUDA 和视频中清晰可见的 40mm ArUco 基准卡；未安装或未识别到基准卡时任务会明确失败，不再回退占位 GLB。
- 数据库删除/改名同步到板端尚未实现（导入新模型会同步上传并做断口分割）。
