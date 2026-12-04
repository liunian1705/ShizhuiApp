# 拾缀 · Shizhui

> 文物碎片缀合（拼对）演示客户端 · HarmonyOS / ArkTS

「拾缀」把板端（RK3588）算出的 Top-3 拼合候选，以考古人员能判断的方式呈现出来：3D 查看待缀合碎片，
逐条给出「形 / 纹 / 文」三项证据分、RMSE 与接触面积，并支持人工给出否决理由（人在回路）。
板端没启动时自动回落到内置演示数据，离线也能完整演示。

> 这是按《文物碎片缀合 · 项目实施指南》做的**冲刺期最小闭环**版本：只有 1 个结果页，板端匹配算法不在本仓库。

## 功能

- **3D 碎片查看**：`Component3D` 自动场景模式加载 glTF，拖动旋转、双指缩放
- **Top-3 候选**：综合分 + 形 / 纹 / 文 三根分项分数条 + RMSE（mm）+ 接触面积
- **低置信度提示**：Top-1 分数 < 0.5 时明确提示「建议人工复核」，而不是照样排序
- **人在回路否决**：断口不符 / 纹饰不符 / 已知非同坑 / 其他，四选一，被否决项置灰
- **双数据源**：板端 `POST /match` 优先，失败自动回落 `rawfile/mock` 演示数据
- **板端地址记忆**：输入一次，下次自动带回（Preferences）

## 环境要求

| 组件 | 版本 / 说明 |
| --- | --- |
| DevEco Studio | **26.0.1**（工程 `modelVersion` 为 `26.0.1`，原工程由 26.0.1.290 创建） |
| HarmonyOS SDK | **API 26**（`compileSdkVersion: 26`），随 DevEco 一起装 |
| 兼容版本 | `compatibleSdkVersion: 5.0.0(12)`，即 HarmonyOS 5.0 及以上 |
| hvigor | 6.26.20（DevEco 自带） |
| 设备 | 真机或模拟器；**Component3D 不支持 DevEco 预览器** |

仓库**不含** IDE、SDK、签名材料与构建缓存，原因和替代方案见 [docs/ENVIRONMENT.md](docs/ENVIRONMENT.md)。

## 快速开始

1. 安装 **DevEco Studio 26.0.1**（[华为开发者官网](https://developer.huawei.com/consumer/cn/deveco-studio/)）。
2. 克隆或解压本仓库。
3. DevEco Studio → `File > Open`，选择**工程根目录**（含 `build-profile.json5` 的那一层），等待 Sync 完成。
   Sync 会自动执行 `ohpm install` 拉取 `@ohos/hypium`、`@ohos/hamock` 两个测试依赖。
4. 配置签名：`File > Project Structure > Project > Signing Configs`，勾选 **Automatically generate signature**，
   登录华为账号，由 IDE 生成本机签名材料。
5. 连接真机（开启开发者模式 + USB 调试）或启动模拟器，点击 Run `entry`。
6. 页面默认显示内置演示数据（顶部标注「演示模式」）。要连板端：在底部输入框填
   `http://<板端IP>:8080`，点「切到板端」。

> 首次打开若提示 SDK / 插件版本不匹配，用 DevEco 的 SDK Manager 补装 **API 26** 对应组件即可。

## 目录结构

```
.
├── AppScope/                    应用级配置（bundleName、版本、图标）
├── entry/                       entry 模块（手机 / 平板）
│   └── src/main/
│       ├── ets/
│       │   ├── pages/ResultPage.ets        结果页（唯一页面，UI 与交互）
│       │   ├── common/MatchApi.ets         板端 HTTP 接口层
│       │   ├── model/Candidate.ets         数据契约 + 格式化 + 否决理由
│       │   ├── components/ScoreBar.ets     分项分数条组件
│       │   ├── entryability/               UIAbility（加载 ResultPage）
│       │   └── entrybackupability/         备份扩展（模板代码）
│       └── resources/
│           ├── rawfile/mock/candidates_P03.json   演示数据
│           └── rawfile/models/piece.glb           演示用碎陶片模型
├── entry/src/test, entry/src/ohosTest   单元测试 / 设备测试（DevEco 模板）
├── docs/                        环境搭建、Git 使用说明
├── scripts/check-env.ps1        本地环境自检脚本
├── build-profile.json5          构建配置（SDK 版本、产物）
└── hvigorfile.ts, hvigor/       hvigor 构建脚本与配置
```

## 数据接口

结果页只依赖一个接口：`POST {baseUrl}/match`。

请求：

```json
{ "piece_id": "P03", "topk": 3 }
```

响应（字段与 `model/Candidate.ets` 严格对应，单位统一为 mm）：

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
| `score` | 综合分，0–1，页面显示为百分比（保留 1 位小数） |
| `shape` / `pattern` / `text` | 形 / 纹 / 文 三项证据分，0–1；`text` 可为 `null`（显示「—」而不是 0） |
| `rmse_mm` | 断口配准误差，毫米 |
| `contact_ratio` | 接触面积比，0–1 |
| `section_img` | 断面图相对路径（板端产物，当前页面未渲染） |

超时策略：连接 5 s（IP 填错快速失败）、读取 60 s（板端预算约 25 s，RK3588 降频会更慢）。

## 常见问题

**3D 区域黑屏 / 预览器不显示？**
`Component3D` 在 DevEco 预览器中不受支持，必须用真机或模拟器运行。

**Run 时提示没有签名？**
仓库不提交签名。按「快速开始」第 4 步开启自动签名即可；`.sign/`、`local.properties` 都已被 `.gitignore` 忽略。

**连板端失败？**
确认手机与板端在同一网段、地址端口正确、板端 `/match` 已启动；失败时页面会自动回到演示模式并给出提示。

**板端是明文 HTTP 会被拦吗？**
多数情况可直接访问；若目标设备策略拦截明文请求，需要在 `module.json5` 里补网络安全配置（本工程未内置）。

**换一台电脑后编译报错 / 找不到文件？**
删掉 `.hvigor/`、`entry/build/`、`.idea/`、`oh_modules/` 后重新 Open + Sync；这些目录本来就不入库。

## 已知限制 / 路线图

- 只有结果页；首页/引导页、扫描入口、`/quality` 等接口在 P1 计划中
- 片号写死 `P03`，尚未参数化
- 否决记录只存在内存（注释里的「导出 CSV 行」未实现）
- 断面图 `section_img` 尚未展示

欢迎提 Issue / PR。

## 许可证

[MIT](LICENSE)
