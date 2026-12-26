# 拾缀 · Shizhui

> 文物碎片缀合（拼对）客户端 · HarmonyOS / ArkTS

「拾缀」把板端（RK3588）算出的 Top-3 拼合候选，以考古人员能判断的方式呈现出来：3D 查看待缀合碎片，
逐条给出「形 / 纹 / 文」三项证据分、RMSE 与接触面积，并支持人工给出否决理由（人在回路）。
真实任务链路不会回落到内置演示数据（板端匹配失败会明确提示）；App 首页保留的「演示数据」入口只用于离线浏览界面。电脑端只展示板端真实分析结果，不内置任何示例候选或报告数据。

> 这是按《文物碎片缀合 · 项目实施指南》做的版本：**引导 / 采集 / 候选 / 详情 / 历史 / 任务流 / 建议书** 页面已可用，
> 分布式流转仍在路线图中。演示数据均为示意，不是真实匹配结果。

## 功能

- **引导页**：板端地址手填 / **扫码填入**、连通检测、板端版本（`GET /version`，可选）、演示/板端数据源切换、碎片选择、今日处理/接受/否决/新增、最近记录
- **新建碎片**：自动取下一个片号（可改）、选择关联的离线演示数据组（仅演示模式），保存后直接进入候选流程
- **候选页**：`Component3D` 查看**真实 3D 模型**（板端模式按候选 `pair_glb` 下载两片拼合 GLB 到应用沙盒加载，缺失时加载本次重建的 `20_mesh/<片号>.glb` 单片；内置示例模型仅在显式演示模式使用）；点选候选卡片切换该候选的**双片拼合预览**（演示资产带 0.45s 吸附动画与音效，可开关匹配线与接触带、可重播），卡片高亮当前预览项，"查看详情"仍进详情页；Top-3 候选含综合分、形/纹/文三根分数条、RMSE、接触面积；低置信度提示；断口旋转对称（方向不唯一）时同时显示原始匹配强度并提示人工定向
- **详情页**：配准剖面图（`section_img`）、三项证据、接受 / 否决（四选一理由）
- **人在回路**：接受与否决写入本地记录，可一键导出 CSV（`piece_id,candidate_id,action,reason,score,time`）
- **采集页（MVP）**：Camera Kit 预览、**手动开始/停止录制**（建议 10–20 秒）、构图引导框、录后抽 10 帧质检（锐度/过曝/欠曝，提示第几秒糊）；**快速模式**不要求基准卡（板端做无尺度相似匹配），**精细模式**支持基准卡 / 参照物 / 输入尺寸三种尺度来源
- **我的数据库（方案 B）**：进入「引导页 → 我的数据库」，可新建并命名自己的碎片库、预导入多个 `.glb` 碎片模型（可重命名库、删除碎片或整库）；手机每次只拍一个新碎片，分析前在任务页选「库内比对」并指定数据库
- **板端任务流（方案 A / B 可选）**：分析前选择分析方式——**双片互拼**（方案 A：上传两个碎片视频，板端分别重建后互相比对，返回两片拼接结果）或**库内比对**（方案 B：上传一个新碎片视频，与所选数据库中的预导入碎片比对）；`/quality → /piece/upload → /fracture → /match → /report/pdf` 五步串行，带步骤进度、耗时、超时与失败重试；没有采集页时可直接选手机里的视频/基准卡照片跑通全链路
- **缀合建议书（PDF）**：板端按 A4 八页生成（封面、结论摘要、候选清单、形/纹证据、采集质量、人工核验、方法与限制），手机 `GET /report/pdf` 拉取、本地缓存后用 PDF Kit 的 `PdfView` 预览，可交给系统分享；报告编号形如 `R-20261206-P07-001`
- **历史页**：今日/接受率/否决统计、**否决理由分布**、按碎片汇总、完整记录列表、CSV 导出、清空
- **双数据源**：板端 `POST /match` 优先；真实任务失败会明确报错、不自动回落；仅 App 显式演示模式读取 `rawfile/mock` 离线示例
- **平板适配**：宽度 ≥ 720vp 时自动切换为「左 3D / 右 候选」双栏
- **电脑端桥接与实时大屏**：电脑端不提供示例数据，`/api/state`、`/3d`、`/live` 全部来自板端真实分析（板端 `/state` 与 SSE 任务推送，见下文）

## 环境要求

| 组件 | 版本 / 说明 |
| --- | --- |
| DevEco Studio | **26.0.1**（工程 `modelVersion` 为 `26.0.1`） |
| HarmonyOS SDK | **API 26**（`compileSdkVersion: 26`），随 DevEco 一起装 |
| 兼容版本 | `compatibleSdkVersion: 5.0.0(12)`，即 HarmonyOS 5.0 及以上 |
| hvigor | 6.26.x（DevEco 自带） |
| 设备 | 真机或模拟器；**Component3D 不支持 DevEco 预览器** |

仓库**不含** IDE、SDK、签名材料与构建缓存，原因和替代方案见 [docs/ENVIRONMENT.md](docs/ENVIRONMENT.md)。

## 快速开始

1. 安装 **DevEco Studio 26.0.1**（[华为开发者官网](https://developer.huawei.com/consumer/cn/deveco-studio/)）。
2. 克隆或解压本仓库。
3. DevEco Studio → `File > Open`，选择**工程根目录**（含 `build-profile.json5` 的那一层），等待 Sync。
4. 配置签名：`File > Project Structure > Project > Signing Configs`，勾选 **Automatically generate signature** 并登录华为账号。
5. 连接真机或模拟器，Run `entry`，App 启动后进入**引导页**。
6. 直接点一片碎片（如 P03）即可看候选；要连板端，在引导页填 `http://<板端IP>:8080` 并点「检测」。

> 首次打开若提示 SDK / 插件版本不匹配，用 DevEco 的 SDK Manager 补装 **API 26** 组件。

## 电脑端桥接 + 实时大屏（不提供示例数据）

`tools/mock-server.js` 是电脑端桥接服务，它**不产生任何候选或报告数据**：

- 必须设置 `BOARD_URL`（板端服务地址，如 `http://192.168.x.x:8080`），未设置会直接退出，避免误连到假数据；
- `/api/state`、首页 `/`、`/3d` 的数据全部来自板端 `GET /state`（板端真实分析的 `20_mesh` / `40_match` 资产经 `/assets/` 代理）；
- `/match`、`/quality`、`/piece/upload`、`/fracture`、`/report/pdf`、`/report`、`/libraries` 全部转发/桥接到板端或真实重建，不再返回内置示例数据；`/models/` 已禁用（404）。

```powershell
# 电脑桥接 + 大屏（端口 8090，板端服务需已启动）
$env:BOARD_URL = 'http://<板端IP>:8080'
$env:SHIZHUI_RECON = 'auto'      # auto | off | require，见下文
node tools/mock-server.js 8090
```

- 电脑浏览器打开 `http://localhost:8090`：板端真实分析结果总览（数据来自 `/api/state` → 板端 `/state`，不是 mock 文件）。
- **大屏实时监测**：`http://localhost:8090/live` —— 手机/电脑发起任务时实时显示五步进度、采集质检、碎片参数、断口分析、候选 Top-3 评分，并在 `/match` 返回后自动加载真实 3D 拼合模型（板端 `pair_glb`，缺失时回退真实单片 `mesh`）；断线退回 `/api/live` 轮询。分析仍在板端完成，电脑只接收和展示。
- **大屏 3D 拼合预览**：`http://localhost:8090/3d` —— 模型与剖面图来自板端 `pair_glb` / `mesh` / `section_img`，经桥接 `/assets/` 代理；支持候选切换、自动旋转、拖动/滚轮缩放、吸附动画重播、匹配线/接触带开关、剖面图、音效和全屏。
- **发起任务**：页面右上角「发起任务」可选择「双片互拼」或「库内比对」，必须选真实视频/基准卡文件，并走真实的 COLMAP 重建 + 板端质检/断口/匹配/报告，不使用占位素材。
- 手机 App 的「板端地址」填 `http://<电脑局域网IP>:8090`（经桥接后大屏可见）；也可直连板端 8080（此时电脑大屏不参与展示）。
- 同一台电脑上同时跑板端和桥接时，桥接用 8090、板端用 8080，避免端口冲突。

手机与电脑需在同一局域网；Windows 首次运行会弹防火墙提示，选「允许访问」。

## 接入真实板端算法（电脑重建 + 板端分析 + 电脑大屏）

`board/code/` 是已并入仓库的板端算法服务（RK3588），采用推荐架构：

- **电脑负责重建**：手机上传视频后，桥接服务在电脑上用 `board/code/recon/`（COLMAP CLI + Open3D）从视频重建 GLB + 点云；
  COLMAP 不迁移到 RK3588。
- **板端负责分析**：板端 `board/code/match/server.py` 做质检、断口分割、匹配、报告；匹配层支持
  `single / pair / library` 三种模式，`pair` 只比两片并输出两片对齐后的 `pair_glb` + `T`。
- **电脑端负责实时展示**：桥接服务 `tools/mock-server.js` 把每一步数据落进实时任务并通过 SSE 推给 `/live`，
  3D 拼合模型和剖面图经 `/assets/` 代理到大屏。

启动（详见 [board/README.md](board/README.md)）：

```powershell
# 1) 板端（RK3588，端口 8080）
pip install -r board/requirements-board.txt
python board/code/match/server.py 8080

# 2) 电脑桥接 + 大屏（端口 8090）
pip install -r board/requirements-pc.txt      # 另需安装 COLMAP，可设 COLMAP_EXE
$env:BOARD_URL  = 'http://127.0.0.1:8080'
$env:SHIZHUI_RECON = 'auto'                   # auto | off | require
node tools/mock-server.js 8090
```

- 手机 App 板端地址填 **电脑局域网 IP:8090**（经桥接，电脑大屏实时可见）；直连板端 8080 则电脑大屏收不到数据。
- 电脑浏览器打开 `http://localhost:8090/live` 看实时分析数据与 3D 拼合结果。
- **真实视频链路（App 不再携带占位素材）**：任务页必须实际选择/采集视频（双片互拼需要两段视频）；手机只上传视频、基准卡与真实质检 `meta.json`，上传模型阶段由电脑桥接从视频跑 COLMAP 重建并做 ArUco 尺度换算，重建失败会直接报错，**不再回退上传占位 GLB**。电脑必须装好 `board/requirements-pc.txt`（numpy / scipy / opencv-python / trimesh / Pillow / open3d）、COLMAP 可执行文件（默认 `tools/colmap-3.13.0/bin/colmap.exe`，可用 `COLMAP_EXE` 指定），且视频中需出现 40mm ArUco 基准卡。`SHIZHUI_RECON=off` 只用于测试桥接转发，真实分析会失败。
- 双模式：任务页选择「双片互拼」上传两段视频（`mode=pair`），或选择「库内比对」+ 自建数据库上传一段视频（`mode=library`，桥接会先把库内 GLB 同步到板端做断口分割）。

## 目录结构

```
.
├── AppScope/                    应用级配置（bundleName、版本、图标）
├── entry/                       entry 模块（手机 / 平板）
│   └── src/main/
│       ├── ets/
│       │   ├── pages/HomePage.ets          引导页
│       │   ├── pages/CapturePage.ets       采集页（录制 + 抽帧质检）
│       │   ├── pages/JobPage.ets           板端任务流（五步）
│       │   ├── pages/ResultPage.ets        候选页（3D + Top-3）
│       │   ├── pages/DetailPage.ets        详情页（剖面图 + 接受/否决）
│       │   ├── pages/HistoryPage.ets       历史页（记录 + CSV 导出）
│       │   ├── pages/ReportPage.ets        建议书 PDF 预览
│       │   ├── pages/LibraryPage.ets       我的数据库（新建/命名/导入/删除库与碎片）
│       │   ├── common/ApiClient.ets        五接口客户端（multipart / PDF）
│       │   ├── common/MatchApi.ets         板端 HTTP 接口层
│       │   ├── common/LibraryApi.ets       用户碎片数据库接口客户端
│       │   ├── common/PdfCache.ets         建议书 PDF 本地缓存
│       │   ├── common/RecordStore.ets      本地处理记录
│       │   ├── common/CsvExport.ets        CSV 导出
│       │   ├── common/ImageLoader.ets      rawfile / HTTP 图片加载
│       │   ├── model/Candidate.ets         候选数据契约
│       │   └── model/Records.ets           处理记录契约
│       └── resources/
│           ├── rawfile/mock/candidates_P03.json   离线演示数据（App 显式演示模式使用，P01/P07 同）
│           ├── rawfile/mock/sections/*.png        离线配准剖面示意图
│           └── rawfile/models/piece.glb           离线演示用碎陶片模型
├── tools/mock-server.js         电脑端桥接服务（唯一数据来源是板端，不自带演示数据）
├── tools/mock-libraries/        桥接服务的用户数据库运行时数据（不入库）
├── tools/web/viewer3d.html      大屏 3D 拼合预览页（three.js 已本地化到 tools/web/vendor/）
├── tools/web/live.html          大屏实时监测页（SSE 实时接收板端数据 + 3D 拼合结果）
├── tools/report/report_pdf.py   建议书 PDF 生成器（Pillow 画 A4 八页）
├── tools/mock-reports/          样例 PDF、meta 与调试用 PNG
├── board/                       板端算法（已并入：code/ 板端+电脑重建+报告，README.md 说明）
├── docs/                        环境搭建、Git 使用说明
├── scripts/check-env.ps1        本地环境自检
└── build-profile.json5 / hvigorfile.ts / hvigor/
```

## 数据接口

结果页依赖 `POST {baseUrl}/match`：

请求：

```json
{ "piece_id": "P03", "topk": 3, "mode": "pair", "candidate_id": "P07" }
```

`mode` 可选值：`pair`（方案 A 双片互拼，需同时传 `candidate_id`）或 `library`（方案 B 库内比对，需传 `library_id`）；不传时兼容旧行为。
请求头 `X-Job-Id` 可选：手机任务页会带上同一个任务号，板端据此把 5 个接口的进度聚合成电脑端的同一条实时任务。

响应：

```json
{
  "piece_id": "P03",
  "generated_at": "2026-12-01T14:22:31+08:00",
  "elapsed_ms": 24180,
  "candidates": [
    {
      "rank": 1,
      "piece_id": "P07",
      "score": 0.871,
      "shape": 0.90,
      "pattern": 0.78,
      "text": null,
      "rmse_mm": 0.31,
      "contact_ratio": 0.84,
      "section_img": "40_match/P03-P07/section.png"
    }
  ]
}
```

| 字段 | 含义 |
| --- | --- |
| `score` | 综合分 0–1，显示为百分比（保留 1 位小数） |
| `shape` / `pattern` / `text` | 形 / 纹 / 文 证据分，0–1；`text` 可为 `null`（显示「—」） |
| `rmse_mm` | 断口配准误差（mm） |
| `contact_ratio` | 接触面积比 0–1 |
| `section_img` | 剖面图相对路径：App 会请求 `{baseUrl}/assets/{section_img}`，失败时回落本地示意图 |

超时：连接 5 s、读取 60 s（板端预算约 25 s，RK3588 降频会更慢）。

### 任务流（五个接口）

| 接口 | 方法 | 入参 | 出参 |
| --- | --- | --- | --- |
| `/quality` | POST | multipart：`raw.mp4` + `card.jpg` | `{pass, reason, suggestion, n_frames}` |
| `/piece/upload` | POST | multipart：`P0X.glb` + `meta.json` | `{piece_id, ok}` |
| `/fracture` | POST | `{piece_id, auto}` | `{fracture_area_mm2, iou_est, boundary_points, path}` |
| `/match` | POST | `{piece_id, topk}` | 候选列表 |
| `/report` | GET | `?piece_id=P03` | 缀合建议书（JSON，页面原样展示） |
| `/report/pdf` | GET | `?piece_id=P03[&fresh=1]` | A4 八页 PDF（`application/pdf`）；`fresh=1` 强制重新生成 |

### 用户碎片数据库（电脑桥接服务）

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/libraries` | GET | 列出所有数据库（初始为空，由用户新建命名） |
| `/libraries` | POST | 新建数据库 `{name}` |
| `/libraries/{id}/rename` | POST | 重命名 `{name}` |
| `/libraries/{id}` | DELETE | 删除整个数据库及其模型文件 |
| `/libraries/{id}/pieces` | POST | multipart 导入碎片：`meta`（`{piece_id, name, material, ...}`）+ `model`（`.glb`）；同片号覆盖 |
| `/libraries/{id}/pieces/{piece}` | DELETE | 从库中删除一个碎片 |

`library` 模式由板端 `rank.py` 对库内碎片做真实几何/纹饰匹配（桥接会先把库内 GLB 同步到板端 `/piece/upload` + `/fracture`），电脑端只负责保存库与转发，不再合成演示分数。

App 端任务流在「引导页 → 任务流」：五步串行，显示每步耗时，失败可重试。上传走内存 multipart，
**单文件上限 100 MB**（采集页 1080p / 8 Mbps 录制，10 秒约 10 MB、20 秒约 20 MB）；
上传走内存拼装，超过 60 MB 时内存峰值和耗时都会明显上升，建议拍摄 10–20 秒即可。
更大文件可改用 `request.uploadFile` 的流式上传（拿不到响应体，需要板端配合回查任务结果）。
`/version` 是可选接口，用于引导页显示板端版本。

> 若第一步报 **Operation timeout**：说明手机到板端的 TCP 连接超时，视频还没开始上传。
> 先确认手机和板端在同一网段（手机 Wi-Fi 详情里的 IP 与板端 IP 前三段一致），
> 再用手机浏览器打开 `http://板端IP:8080/version` 验证；Windows 板端还需放行 8080 端口防火墙。
> App 现在会在上传前先探测连通性，失败时直接给出“无法连接板端…”的明确提示。

CSV 导出字段：`piece_id,candidate_id,action,reason,score,time`，带 UTF-8 BOM，Excel 直接打开不乱码。

## 常见问题

**3D 区域黑屏 / 预览器不显示？**
`Component3D` 在 DevEco 预览器中不支持，必须真机或模拟器。

**Run 时提示没有签名？**
仓库不提交签名。按「快速开始」第 4 步开启自动签名；`.sign/`、`local.properties` 都已被 `.gitignore` 忽略。

**连板端失败？**
确认手机与板端同网段、地址端口正确、`/match` 已启动；板端匹配失败会明确报错，不会自动回落到演示数据。
地址输入会自动去掉首尾空格与末尾斜杠、缺少 `http://` 时自动补全（避免拼出
`//quality` 导致第一步 404）；任务页失败提示会带上具体原因（如 `HTTP 404`、超时）。
用电脑桥接时，务必保持 `node tools/mock-server.js` 窗口运行，且设置正确 `BOARD_URL`、板端服务已启动，并允许 Windows 防火墙中的 Node.js 入站。

**导出 CSV 没反应？**
导出会弹系统保存框，选目录后保存；模拟器上没有文件选择器时可能不可用，请用真机。

**换一台电脑后编译报错？**
删掉 `.hvigor/`、`entry/build/`、`.idea/`、`oh_modules/` 后重新 Open + Sync。

## 已知限制 / 路线图

- 采集页的四角 ArUco **实时检测**尚未接入（当前是静态构图引导框，基准卡的标记可见性由板端 `/quality` 校验）；需要 NAPI + OpenCV
- 建议书的「纹理带展开图」仍是占位（板端尚未输出该图）；报告页只做预览与系统分享，未做本地另存为 PDF
- 设备没有 PDF Kit 时，报告页不再崩溃：会自动降级为缓存提示，并可用「浏览器」直接打开板端 `/report/pdf`；分享依赖系统有 PDF 接收方
- 分布式流转（手机 → 平板）未实现
- 「我的数据库」由电脑桥接服务（`tools/mock-libraries/`）持久化；导入的 GLB 会同步到板端 `/piece/upload` + `/fracture` 后才能参与板端 `library` 模式真实匹配，删除/改名暂未同步板端
- 真实板端匹配需要 `board/requirements-board.txt` 依赖；电脑端重建需要 COLMAP + Open3D（`board/requirements-pc.txt`）；手机端结果页会按板端返回的 `pair_glb` 下载真实 GLB 到应用沙盒后加载（缺失时加载 `20_mesh/<片号>.glb` 真实重建单片），只有 App 显式演示模式才使用 rawfile 示例模型
- 电脑端不提供任何演示/示例候选或 3D 模型，只展示板端真实分析结果；App 显式演示模式下的模型与剖面图为示意（`rawfile/models/pairs/*.glb` 与 `rawfile/audio/snap.wav` 由 `tools/make_demo_assets.py` 从 `piece.glb` 程序化切分生成）

## 许可证

[MIT](LICENSE)
