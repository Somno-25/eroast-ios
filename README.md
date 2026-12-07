<div align="center">

<img src="ERoast/Assets.xcassets/AppIcon.appiconset/icon-1024.png" width="84" alt="ERoast App Icon" />

# 烘豆 ERoast

<p>面向 E-Meter / ERoast 全热风烘豆机的原生 iOS 客户端（SwiftUI · CoreBluetooth · Swift Charts，无第三方依赖）</p>

<p>
  <img src="https://img.shields.io/badge/Platform-iOS%2017%2B-171717?style=flat-square&labelColor=f2f2f2" alt="Platform iOS 17+" />
  <img src="https://img.shields.io/badge/Version-0.7.7-8C5A2B?style=flat-square&labelColor=f2f2f2" alt="Version 0.7.7" />
  <img src="https://img.shields.io/badge/Protocol-BLE%20%C2%B7%20Modbus%20RTU-171717?style=flat-square&labelColor=f2f2f2" alt="BLE Modbus RTU" />
  <img src="https://img.shields.io/badge/Bundle-com.somno25.eroast-525252?style=flat-square&labelColor=f2f2f2" alt="Bundle ID" />
</p>

<p>
  <a href="#界面预览">界面预览</a> ·
  <a href="#核心功能">核心功能</a> ·
  <a href="#安装方式">安装方式</a> ·
  <a href="#开发与构建">开发与构建</a> ·
  <a href="#项目结构">项目结构</a> ·
  <a href="#相关文档">相关文档</a>
</p>

</div>

---

视觉风格参照 [brew-guide](https://github.com/Somno-25/brew-guide) 的扁平灰阶体系，工程组织与自签源发布沿用 [BeanCard](https://github.com/Somno-25/beancard-native)。实机验证型号为 `E-Meter230 BLE`（硬件协议细节见 [docs/eroast-protocol.md](docs/eroast-protocol.md)）。

## 界面预览

<div align="center">
<table>
  <tr>
    <td align="center"><img src="shots/roast.png" width="195" alt="实时烘焙（浅色）" /><br /><sub><b>实时烘焙 · 浅色</b></sub></td>
    <td align="center"><img src="shots/roast-dark.png" width="195" alt="实时烘焙（深色）" /><br /><sub><b>实时烘焙 · 深色</b></sub></td>
    <td align="center"><img src="shots/following.png" width="195" alt="曲线跟随" /><br /><sub><b>曲线跟随</b></sub></td>
    <td align="center"><img src="shots/records.png" width="195" alt="烘焙记录" /><br /><sub><b>烘焙记录</b></sub></td>
  </tr>
</table>
</div>

> [!NOTE]
> 上述截图由内置演示模式（`--demo-screen`）生成，用于展示基础灰阶风格；当前 `0.7.7` 实际界面已升级为双坐标系小图（RoR 独立轨 + 火风同轨）、斜向引线事件旗标与目标 RoR 接管条。

## 核心功能

| 模块 | 能力说明 |
| :--- | :--- |
| **BLE + Modbus 控制** | 动态发现 `FFF` / `FFE` 服务并按特征属性选择读写与通知通道；半双工写礼让避免串口撞包、静态寄存器降频轮询、快速连点合并、回显即时刷新；后台 `bluetooth-central` 保活、20 秒心跳断连检测与自动重连。 |
| **烘豆机直控与参数** | 支持启动、投豆、排豆（保留曲线）、停止（连发两次停止并清空曲线）、火力（±5% 或直接覆写输入）、风力（±1% 或直接覆写输入），以及 PID 与保护参数读写（`R20–R24 / R28 / R29`）。 |
| **双坐标系实时图表** | 主温度图（豆温实线 + 目标曲线虚线、动态纵轴下界、手势拖动查点、2D 防重叠斜向引线事件旗标）+ 下方双坐标系小图（15 秒滑动线性回归 RoR 独立 `℃/min` 轨 + 火力/风力共享 `0–100%` 轨）。 |
| **曲线跟随与自动化** | **曲线跟随**：选定曲线点「投豆」清零计时并开 PID，每秒向 `R9` 下发目标温度；**目标 RoR 接管**：按目标 RoR 动态推算 `R9`（支持 ±0.5 ℃/min 微调与领先豆温 ≤8 ℃ 防饱和）；支持**自动风力**（触发豆温切换 + 2 秒回读校验）与**自动排豆**（豆温/时间双条件）。 |
| **事件与热风复盘统计** | 固定 5 列单行事件栏（脱水 / 一爆 / 一爆末 / 二爆 / 出豆），自动计算发展时间、发展率、生/熟豆重与失重率、一爆前 60s RoR、一爆后温升以及发展段 RoR 均值与范围。 |
| **Artisan `.alog` 兼容** | 支持导入 JSON 与 Python 字典格式 `.alog`（解析 `computed` 与 `timeindex` 标记点，非 1 秒采样自动插值），支持文件选择器、共享菜单与「文件 → 我的 iPhone → 烘豆」目录导入；记录支持导出 `.alog` / JSON 或一键生成新目标曲线。 |
| **AI 复盘与云端同步** | 详情页支持一键复制结构化烘焙报告给 Gemini；在设置页配置自建 Cloudflare Coffee Hub 后，支持烘完自动/手动上传记录，并在「目标曲线」面板一键拉取 AI 通过 MCP 下发的目标曲线。 |

> [!WARNING]
> 启动、投豆、排豆、停止与火力/风力调节均为点击即发的写指令；蓝牙断开或退出 App 不会让烘豆机自动停火，异常情况请以烘豆机面板为准。

## 安装方式

### 1. 添加自签源（推荐，AltStore / SideStore / Feather 等）

在签名工具中添加本仓库软件源（由 `scripts/build-source.mjs` 自动维护，保留最近 6 个版本；GitHub Raw 存在最长 5 分钟缓存）：

```text
https://raw.githubusercontent.com/Somno-25/eroast-ios/source/source.json
```

### 2. 手动下载未签名 IPA

前往 [Releases](../../releases) 下载最新的 `ERoast-v<版本>.<构建号>-unsigned.ipa`，配合 Sideloadly 与个人 Apple ID 自签安装（需 iOS 17.0 及以上）。

## 开发与构建

**macOS（Xcode + XcodeGen）**：

```sh
brew install xcodegen
xcodegen generate
open ERoast.xcodeproj
```

<details>
<summary>进阶：Windows + WSL2 本地一键发包、演示模式与 CI 兜底</summary>

**Windows + WSL2 本地编译 Release 真机包并发布 Release + 自签源**（依赖 WSL 中的 `omarchy-apple-dev` 与已登录的 `gh` CLI）：

```powershell
# 仅本地编译 Release 真机包并打包 IPA（不上传）
node scripts/release-local.mjs --dry-run

# 本地编译打包、创建 GitHub Release 并同步更新 source 分支
node scripts/release-local.mjs --notes "本次更新说明"
```

**内置演示模式**（无需连接实体烘豆机，支持 `roast` / `following` / `empty` / `settings` / `curves` / `devices` / `records` / `record`）：

```text
--demo-screen roast
```

**GitHub Actions**：[.github/workflows/build.yml](.github/workflows/build.yml) 保留为 `pull_request` 检查与 `workflow_dispatch` 手动触发兜底。

</details>

## 项目结构

| 路径 | 说明 |
| :--- | :--- |
| `ERoast/App/` | 应用入口（`ERoastApp`）与顶栏/底部抽屉路由（`RootView`） |
| `ERoast/Ble/` | CoreBluetooth 中心管理与低延迟轮询/写队列（`ERoastCentral`）、Modbus RTU 帧编解码（`ModbusFrame`）、寄存器表（`RegisterMap`） |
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
