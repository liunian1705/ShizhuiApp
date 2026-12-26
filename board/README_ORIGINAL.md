# 拾缀 · 板端算法代码包

2026-12-25　从板子 `~/shizhui/code` 取出的完整算法代码，纯 Python + numpy/scipy，
**不依赖 open3d**（RK3588 上装不了，已经全部用 numpy/scipy 重写）。

## 目录

| 目录 | 对应章节 | 内容 |
|---|---|---|
| `recon/` | 第 5 章 重建 | `recon.py`（COLMAP 全流程）、`mesh_piece.py`（GLB 导出）、`aruco_scale.py`、`colmap_io.py`、`photometric.py`、`ply_stats.py` |
| `fracture/` | 第 6 章 断口 | `fracture.py`（三级分割、平面生长、边界、特征）、`fracture_eval.py`（6.6 验收） |
| `match/` | 第 7 章 + 第 8 章 | `geom_np.py`、`shape_match.py`（形匹配 + point-to-plane ICP）、`pattern_match.py`（纹饰 CIEDE2000）、`rank.py`、`eval_topk.py`、`tune_weights.py`、`similarity.py`（无尺度方案 3 原型）、`server.py`（HTTP 服务） |
| `report/` | 第 8 章 | `report_pdf.py`（八页 A4 建议书，Pillow） |

## 依赖

```
numpy
scipy
opencv-python
trimesh
Pillow
```

板端实测版本：numpy 2.3.5 / scipy 1.16.3 / opencv 4.10.0 / trimesh 4.5.1 / Pillow（apt）。

```bash
pip install -r requirements.txt
```

## 怎么跑

在项目根目录（`code/` 的上一级，数据在 `data/`）：

```bash
# 第 6 章：断口提取
python code/fracture/fracture.py T02A all
#   → data/30_fracture/T02A/features.json（面积、周长、边界、特征）

# 6.6 验收（需要真值）
python code/fracture/fracture_eval.py T01 \
    --truth-json truth/T01_truth.json --truth-mesh truth/T01_cap.stl

# 第 7 章：匹配 + 排序
python code/match/rank.py T02A --topk 3
#   → data/50_out/candidates_T02A.json

# 7.x 评估（配对级 F1 + MRR）
python code/match/eval_topk.py

# 第 8 章：起服务
python code/match/server.py 8080
#   → http://0.0.0.0:8080
```

重建（第 5 章）**只在电脑上跑**（需要 COLMAP 3.13 + CUDA）：

```bash
python code/recon/recon.py <图像目录> --out ...
```

## 数据目录约定

```
data/00_raw/<片号>/raw.mp4        # App 上传的视频
data/10_recon/<片号>/             # COLMAP 中间产物
data/20_mesh/<片号>.glb           # 网格（mm，Y 向上）
data/30_fracture/<片号>/          # features.json / fracture_mask.npy / boundary.json / label.png
data/40_match/<A>-<B>/section.png # 配准剖面图
data/50_out/candidates_<片号>.json、report_<片号>.pdf
truth/T01_truth.json、T01_cap.stl、adjacency.csv
```

## 接口（第 8 章）

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/quality` | 视频质检（multipart：视频 + 基准卡），返回 pass / reason / suggestion |
| POST | `/piece/upload` | 上传 glb + meta.json |
| POST | `/fracture` | `{piece_id}` → 面积、周长、`iou_est` |
| POST | `/match` | `{piece_id, topk}` → candidates（含 `score` / `score_raw` / `ambiguous` / `accepted`） |
| GET | `/report?piece_id=` | 报告 JSON |
| GET | `/report/pdf?piece_id=` | 八页 A4 建议书 |
| GET | `/assets/<path>` | 图片等静态文件（`section_img` 指向这里） |
| GET | `/version`、`/health` | 版本 / 健康检查 |

## 当前验收状态（2026-12-10 实测）

| 项 | 判据 | 实测 | 结论 |
|---|---|---|---|
| 6.6 面积误差 | < 5% | **2.433%** | 通过 |
| 6.6 周长误差 | < 2% | **1.799%** | 通过 |
| 6.6 IoU | ≥ 0.75 | **0.9653** | 通过 |
| 7.x 配对级 F1 | ≥ 0.80 | **1.0** | 通过（3 片冒烟集） |
| 7.x MRR | ≥ 0.85 | **1.0** | 通过（同上） |

板端耗时（RK3588，8 核 CPU）：`/match` ≈ 10 s，`/fracture` ≈ 3–5 s，`/report/pdf` ≈ 3 s。

## 实现上的两个提醒

1. **`GROW_ANGLE_DEG` 默认 45°**（指南写的是 25°）。重建网格的断口边缘被抽稀磨圆了，
   25° 会把边缘切掉一圈，导致面积/周长同时偏小。扫描 25→65° 后取 45°，
   两项指标都进线；详见 `第6章_周长修正记录.md`。
2. **`DILATE_MM` 在当前两级流程里几乎不影响结果**——第二级平面生长会重新确定范围。
   要让它生效，需要把它挪到第二级之后。

## 已知限制

- **真实碎片（白瓷）的重建尚未成功**：表面缺纹理，COLMAP 找不到特征点。这是采集问题，不是算法问题。
- 合成验证件 T01/T02A/B/C 是**圆断口**，面内旋转存在多个等价解 → `score` 会被歧义折半；
  `score_raw` 是未折半的强度（App 里分开显示「匹配强度」和「方向唯一性」）。
- `similarity.py` 是无尺度匹配原型（7 自由度），在形状相似的碎片上会误接受，**默认不要启用**。
- `/quality` 在板端 8.5 s（预算 2 s）；`/fracture` 5.3 s（预算 3 s）——已记录，属已知超预算项。

## 样例

`samples/` 下放了三件小样例，方便看数据格式：

- `features_T02A.json`：断口特征
- `candidates_T02A.json`：匹配候选
- `section_T02A-T02B.png`：配准剖面图
