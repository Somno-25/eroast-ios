# 烘豆 ERoast

面向 E-Meter / ERoast 全热风烘豆机的原生 iOS 客户端（SwiftUI + CoreBluetooth + Swift Charts，无第三方依赖）。视觉风格参照 [brew-guide](https://github.com/Somno-25/brew-guide) 的扁平灰阶体系，工程组织与自签源发布沿用 [BeanCard](https://github.com/Somno-25/beancard-native)。

- **最低系统**：iOS 17.0（iPhone 竖屏，Bundle ID `com.somno25.eroast`）
- **当前版本**：`0.7.7`
- **适配硬件**：基于 ERoast BLE + Modbus RTU 协议的烘豆机（实机验证型号 `E-Meter230 BLE`，协议细节见 [docs/eroast-protocol.md](docs/eroast-protocol.md)）

## 界面预览

> 以下截图由内置演示模式（`--demo-screen`）生成，用于展示基础视觉风格；最新布局包含双坐标系小图、斜向引线事件旗标与目标 RoR 接管条。

| 实时烘焙（浅色） | 实时烘焙（深色） | 曲线跟随 | 烘焙记录 |
| :---: | :---: | :---: | :---: |
| <img src="shots/roast.png" width="200"> | <img src="shots/roast-dark.png" width="200"> | <img src="shots/following.png" width="200"> | <img src="shots/records.png" width="200"> |

## 核心功能

- **BLE + Modbus RTU 控制与低延迟通信**：
  - 动态发现 `FFF` / `FFE` 服务并按特征属性选择写与通知通道；后台 `bluetooth-central` 保活，支持自动重连与 20 秒无数据心跳断连检测。
  - 半双工写礼让机制（等待在途读帧完成再发写帧，避免串口撞包）、静态参数降频轮询、快速连点合并及回显即时刷新。
  - 支持「启动」「投豆」「排豆（保留曲线）」「停止（连发两次停止并清空曲线）」、火力（±5% 或直接输入）、风力（±1% 或直接输入）以及 PID / 保护参数读写（`R20–R24 / R28 / R29`）。
- **实时双坐标系曲线与 15 秒线性回归 RoR**：
  - 主温度图：豆温实线 + 目标曲线虚线，动态纵轴下界、手势按住拖动查点，以及带 2D 碰撞避让的斜向引线事件旗标（主动标记事件与 `.alog` 预设参考节点分层展示）。
  - 下方双坐标系小图：升温率（15 秒滑动最小二乘线性回归，带正负号、独立 `℃/min` 纵轴）+ 火力/风力（共享 `0–100%` 纵轴）。
- **曲线跟随与自动化**：
  - **曲线跟随**：选择目标曲线后点击「投豆」清零计时并开启 PID，按烘豆机计时每秒下发目标温度到 `R9`；曲线走完自动关 PID。
  - **目标 RoR 接管**：开启 PID 按设定目标 RoR 动态推算 `R9`（支持 ±0.5 ℃/min 平滑微调，并限制目标温最多领先实测豆温 8 ℃ 防止积分饱和）。
  - **自动风力 / 自动排豆**：可按触发豆温自动切换起始/目标风力（2 秒后回读校验），以及按触发豆温或时间自动排豆（每锅最多触发一次）。
- **事件标记与全热风关键统计**：
  - 固定 5 列单行事件栏（脱水 / 一爆 / 一爆末 / 二爆 / 出豆），自动记录每锅并计算发展时间、发展率、生/熟豆重与失重率、一爆前 60s RoR、一爆后温升以及发展段 RoR 均值与范围。
- **Artisan `.alog` 双向兼容**：
  - 支持导入 JSON 与 Python 字典格式 `.alog`（自动解析 `computed` 与 `timeindex` 标记点，非 1 秒采样自动插值）；可通过文件选择器、系统共享菜单或「文件 → 我的 iPhone → 烘豆」目录导入。
  - 历史记录支持导出 `.alog`（含生/熟豆重与失重率）和 JSON，也可一键由某锅记录生成新的目标曲线。
- **AI 复盘与云端同步（HubSync）**：
  - 记录详情页支持一键复制结构化烘焙报告供 Gemini 等 AI 分析。
  - 在设置页配置自建 Cloudflare Coffee Hub 地址与口令后，支持烘完自动/手动上传记录，并在「目标曲线」面板一键拉取 AI 下发的新目标曲线。
- **内置 Demo 模式**：通过启动参数 `--demo-screen <roast|following|empty|settings|curves|devices|records|record>` 无需连接真机即可预览各页面。

> **安全说明**：启动、投豆、排豆、停止与火力/风力调节均为点击即发的写指令；蓝牙断开或退出 App 不会让烘豆机自动停火，异常情况请以机器面板为准。

## 安装方式

### 1. 添加自签源（推荐，AltStore / SideStore / Feather 等）

在签名工具中添加软件源地址（由 `scripts/build-source.mjs` 自动维护，保留最近 6 个版本；GitHub Raw 存在最长 5 分钟缓存）：

```text
https://raw.githubusercontent.com/Somno-25/eroast-ios/source/source.json
```

### 2. 手动下载未签名 IPA

前往 [Releases](../../releases) 下载最新的 `ERoast-v<版本>.<构建号>-unsigned.ipa`，配合 Sideloadly 与个人 Apple ID 自签安装（需 iOS 17.0 及以上）。

### 3. 本地源码编译与发布

**macOS（Xcode + XcodeGen）**：

```sh
brew install xcodegen
xcodegen generate
open ERoast.xcodeproj
```

**Windows + WSL2 本地编译并一键发布 Release + 自签源**（依赖 WSL 内配置的 `omarchy-apple-dev` 与已登录的 `gh` CLI）：

```powershell
# 仅本地编译 Release 真机包并打包 IPA（不上传）
node scripts/release-local.mjs --dry-run

# 本地编译打包、创建 GitHub Release 并同步更新 source 分支
node scripts/release-local.mjs --notes "本次更新说明"
```

**GitHub Actions**：[.github/workflows/build.yml](.github/workflows/build.yml) 保留为 `pull_request` 检查与 `workflow_dispatch` 手动触发兜底。

## 项目结构

| 路径 | 说明 |
| :--- | :--- |
| `ERoast/App/` | 应用入口（`ERoastApp`）与顶栏/底部抽屉路由（`RootView`） |
| `ERoast/Ble/` | CoreBluetooth 中心管理与轮询/写队列（`ERoastCentral`）、Modbus RTU 帧编解码（`ModbusFrame`）、寄存器表（`RegisterMap`） |
| `ERoast/Curve/` | 目标曲线模型与 Artisan `.alog` 读写器（`RoastCurve`） |
| `ERoast/Roast/` | 15 秒滑动线性回归 RoR（`RoR`）、自动风力/排豆状态机（`RoastAutomation`）、烘焙记录与统计模型（`RoastRecord`） |
| `ERoast/Store/` | 本地 JSON 持久化（`RoastStore` / `CurveStore`）、用户设置（`AppSettings`）、云端 Hub 同步与 AI 报告生成（`HubSync`） |
| `ERoast/UI/` | SwiftUI 页面、双坐标系图表与斜向引线标注（`RoastView`、`RoastChart`、`RecordsView`、`CurveSheet`、`DeviceSheet`、`SettingsSheet`、`NativeFilePicker`） |
| `ERoast/Support/` | 权限与文件类型声明（`Info.plist`）、演示数据（`Demo`） |
| `ERoastTests/` | Modbus 拆帧、`.alog` 解析、RoR、自动化与存储单元测试 |
| `scripts/` | 自签源生成（`build-source.mjs`）与 WSL 本地一键发布（`release-local.mjs`） |

## 相关文档

- [硬件通讯协议文档](docs/eroast-protocol.md)：BLE 服务/特征发现、Modbus RTU 帧格式、寄存器映射与控制序列
- [架构与开发计划](docs/eroast-ios-plan.md)：技术选型、视觉规范与演进规划
