# 环境搭建与换机指南

本仓库只放**源码**。IDE、SDK、签名材料、构建缓存都不入库，原因和替代做法写在下面。

## 1. 仓库里为什么没有 DevEco Studio / SDK

| 原因 | 说明 |
| --- | --- |
| 体积 | DevEco Studio 安装包约 1–2 GB，装完的 IDE + SDK 通常 **5–10 GB** 量级；GitHub 单文件上限 100 MB，仓库建议 1 GB 以内 |
| 许可 | HarmonyOS SDK / DevEco 的授权不允许把华为的分发物再次打包分发，公开仓库里放 SDK 属于违规再分发 |
| 可移植性 | 直接复制安装目录通常**不能**直接运行：IDE 依赖安装时写入的路径、注册表项、SDK 组件清单，SDK 也由 SDK Manager 管理组件版本 |
| 没有意义 | SDK 需要与 IDE 版本匹配；别人拿到一份旧 SDK 反而会踩版本不匹配的坑 |

### 正确做法：锁版本 + 官方安装 + 自检脚本

1. 锁定版本（见 README 表格）：DevEco Studio **26.0.1**、HarmonyOS SDK **API 26**、hvigor 6.26.20。
2. 从官网下载安装：<https://developer.huawei.com/consumer/cn/deveco-studio/>。
3. 安装时让 IDE 安装 **API 26** 的 SDK（SDK Manager 里勾选对应版本；工程还需要 previewer、toolchains、ets 等默认组件）。
4. 运行自检脚本确认环境：

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\check-env.ps1
   ```

### 想给队友一份「离线环境包」怎么办

可以，但**不要放进 git**。建议：

```
你本地（不入库）
├── ShizhuiApp/                 ← 本仓库
└── _offline/                   ← 已被 .gitignore 忽略的目录（自己建）
    ├── devecostudio-windows-26.0.1.290.zip
    ├── sdk-api26/              ← 可选：SDK Manager 下载后的组件缓存
    └── 安装说明.txt
```

用 U 盘 / 网盘整体拷给队友，队友仍要**执行安装**，而不是直接运行拷贝出来的目录。若确实想省下载时间，
可以让队友用同版本 IDE 的 SDK Manager 指向本地缓存目录，或把同版本 `sdk` 目录整体放到 IDE 安装目录下，
但必须保证 IDE 版本一致（不同版本混用 SDK 会报组件缺失）。

> 一句话：**版本信息可以入库，安装包不要入库。** 仓库里放 `docs/` + 自检脚本，比塞进几个 GB 的二进制更靠谱。

## 2. 签名（每位开发者本地生成）

工程不包含 `.sign/`。首次运行：

1. `File > Project Structure > Project > Signing Configs`
2. 勾选 **Automatically generate signature**，登录华为账号
3. IDE 会在本机生成证书/Profile，并写回本地配置

这些材料与账号绑定，**不要提交**（`.gitignore` 已忽略 `.sign/`）。仓库里的 `build-profile.json5`
保留了 `"signingConfig": "default"` 引用，DevEco 自动签名会把证书材料写到本机 `.sign/sign-config.json5`；
如果 Run 时报 `9568320 / error: no signature file` 且装的是 `entry-default-unsigned.hap`，先确认产品的
`signingConfig` 字段没有被删掉，再重新勾一次自动签名并 Apply / OK。

## 3. 换电脑 / 换路径时的检查清单

本仓库源码中**没有任何绝对路径**，路径问题只可能来自生成物：

- [ ] 删除 `.hvigor/`、`entry/build/`、`.idea/`、`oh_modules/`、`.test/`、`local.properties`
- [ ] DevEco Studio 重新 `Open` 工程根目录，等待 Sync（自动 `ohpm install`）
- [ ] 重新配置自动签名
- [ ] 连接设备后 Run；3D 页面必须真机/模拟器

> 从别人的电脑拷来的工程如果带着 `build/`、`.hvigor/`，里面会残留对方的绝对路径与构建缓存，
> 表现就是「明明代码没动却编译报错」。删掉重来即可，这些目录本来就不入库。

## 4. 版本对照

| 工程字段 | 当前值 | 对应 |
| --- | --- | --- |
| `hvigor/hvigor-config.json5` → `modelVersion` | `26.0.1` | DevEco Studio 26.0.1 |
| `build-profile.json5` → `compileSdkVersion` | `26` | HarmonyOS SDK API 26 |
| `build-profile.json5` → `compatibleSdkVersion` | `5.0.0(12)` | 最低 HarmonyOS 5.0 |
| `runtimeOS` | `HarmonyOS` | 非 OpenHarmony 发行版 |
| 设备类型 | `phone`, `tablet` | 手机 / 平板 |

## 5. 板端联调

- 默认地址是占位符 `http://192.168.1.100:8080`，演示前改成板端真实 IP
- 手机与板端需在同一局域网；板端要监听 `0.0.0.0` 而不是 `127.0.0.1`
- 接口：`POST /match`，请求/响应字段见 README「数据接口」
- 板端没启动不影响演示：页面会自动回落到 `rawfile/mock/candidates_P03.json`
