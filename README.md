<div align="center">

<img src="ERoast/Assets.xcassets/AppIcon.appiconset/icon-1024.png" width="84" alt="ERoast App Icon" />

# 烘豆 ERoast

<p>E-Meter / ERoast 全热风烘豆机的原生 Apple 客户端（iPhone / iPad / Mac），基于 SwiftUI 与 CoreBluetooth，无第三方依赖。</p>

<p>
  <img src="https://img.shields.io/badge/Platform-iOS%20%C2%B7%20iPadOS%2017%2B%20%7C%20macOS%2014%2B-171717?style=flat-square&labelColor=f2f2f2" alt="Platform iOS iPadOS 17+ macOS 14+" />
  <img src="https://img.shields.io/badge/Version-0.9.12-8C5A2B?style=flat-square&labelColor=f2f2f2" alt="Version 0.9.12" />
  <img src="https://img.shields.io/badge/Protocol-BLE%20%C2%B7%20Modbus%20RTU-171717?style=flat-square&labelColor=f2f2f2" alt="BLE Modbus RTU" />
</p>

<p>
  <a href="#界面预览">界面预览</a> ·
  <a href="#核心功能">核心功能</a> ·
  <a href="#兼容设备">兼容设备</a> ·
  <a href="#安装方式">安装方式</a> ·
  <a href="#开发与构建">开发与构建</a> ·
  <a href="#项目结构">项目结构</a>
</p>

</div>

> [!WARNING]
> 启动、投豆、排豆、停止与火力/风力调节均为直接发往烘豆机的写指令（烘焙记录中对停止/排豆/二次投豆均内置二次确认防误触）。蓝牙断开或退出 App **不会**让烘豆机自动停火，异常情况请以烘豆机面板操作为准。

## 界面预览

<!-- TODO: 用 GitHub Actions workflow_dispatch（或本地模拟器 --demo-screen roast/following/records）重新截取 0.7.9 界面后替换，并删除下方 NOTE -->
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
> 截图早于 0.7.x 界面改版，尚未包含双坐标系小图、斜向事件旗标与目标 RoR 接管条。

## 核心功能

| 模块 | 能力说明 |
| :--- | :--- |
| **蓝牙连接** | 自动发现烘豆机串口服务；按键低延迟下发并即时回显；后台保活；4 秒无回包延迟黄标提示，20 秒超时断连自动重连并保留最后读数红警安抚，5 分钟内重连自动续接同一锅。 |
| **烘豆机直控** | 启动、投豆（支持预设初始风力）、排豆（保留曲线）、停止（烘焙中二次确认防误触）；火力 / 风力按步进或回车/完成提交输入（加热中遵循 `R28` 最低风力保护下限）；设备面板直接读写 PID 与保护参数，支持多套 PID 预设（含出厂默认 6/1/8）。 |
| **实时图表** | 豆温、目标曲线、主副图联动拖动查点（含 RoR 与 ΔT）、事件旗标自动避让；顶栏直显目标温、温差 ΔT 与一爆后大号 DTR；下方独立坐标系小图显示 15s RoR 与火/风力。 |
| **灵动岛与实时活动** | 烘豆时自动在灵动岛与锁屏展示实时豆温、计时、实测/目标微曲线与三段阶段进度；一爆后紧凑态自动切换为发展率（DTR），锁屏支持安全阶段打点，蓝牙断连即时红点提醒（可在设置中关闭）。 |
| **曲线跟随与自动化** | 跟随目标曲线逐秒下发目标温度（支持随时取消切回纯手动）；按目标 RoR 接管并实时展示接管目标温；自动风力切换与自动排豆（主屏常驻可点关状态徽章，写失败自动重试）。 |
| **横屏曲线编辑** | 进入编辑自动切换全屏横屏（iPad/Mac 窄窗友好）；支持 PCHIP 单调保形插值拖拽节点、时间/温度直输与长按加速步进、同轴 15 秒预测 RoR 与失速风险提醒、参考幽灵线叠层、历史记录 RDP 自动抽点微调、批处理平移/发展段伸缩及按需懒导出 `.alog`。 |
| **iPad 与 Mac 宽屏适配** | iPad 全方向 Universal 与原生 macOS（Apple Silicon `ERoastMac`）共享整屏横板三工作区（双栏烘焙台 / 全幅曲线库 / 搜索分栏记录）；烘焙中切页顶栏保留实时豆温胶囊；Mac 支持拖拽 `.alog` 导入、菜单栏快捷键（`⌘,`、`⌘1/2/3`、`⌘N`、`⌘S`、`⌘Z`）、防息屏与带备份回滚的 DMG 应用内自更新。 |
| **事件与复盘** | 脱水 / 一爆 / 一爆末 / 二爆 / 出豆打点，支持复盘页补标/微调事件并实时重算 DTR、多锅历史记录或曲线库叠加对比、真实跟线误差（MAE / 偏置 / 超调）评估与全端搜索。 |
| **Artisan `.alog`** | 通过文件选择器、共享菜单或「文件」App 导入 `.alog`（自动兼容华氏度转摄氏度与 Python 字典格式）；记录可导出为 `.alog` / JSON，或直接生成新目标曲线。 |
| **AI 复盘与云端同步** | 一键复制结构化烘焙报告；访问口令存 Keychain 且强制公网 HTTPS；配置自建 Coffee Hub 后可上传记录（失败自动允许重试），并拉取 AI 通过 MCP 下发的目标曲线。 |

寄存器地址、帧格式与控制序列见 [硬件通讯协议文档](docs/eroast-protocol.md)。

## 兼容设备

| 设备 | 状态 |
| :--- | :--- |
| `E-Meter230 BLE` | 实机验证 |
| 其他 E-Meter / ERoast BLE 型号 | 未验证 |

## 安装方式

### 方式一：自签源（推荐，AltStore / SideStore / Feather 等）

```text
https://raw.githubusercontent.com/Somno-25/eroast-ios/source/source.json
```

源由 `scripts/build-source.mjs` 维护，保留最近 6 个版本；GitHub Raw 最长有 5 分钟缓存。

### 方式二：手动安装未签名 IPA（iPhone / iPad）

在 [Releases](https://github.com/Somno-25/eroast-ios/releases) 下载 `ERoast-v<版本>-unsigned.ipa`，用 Sideloadly、轻松签、全能签或 Feather 等工具签名安装（iOS / iPadOS 17.0+，Universal 通用包）。

### 方式三：macOS 原生版（Apple Silicon）

在 [Releases](https://github.com/Somno-25/eroast-ios/releases) 下载 `ERoast-v<版本>-macOS-arm64.dmg`，双击挂载后将 `ERoast.app` 拖入右侧 `Applications` 即可完成安装（macOS 14.0+；安装后支持在应用内「设置 → 软件更新」或菜单栏直接基于 `.dmg` 一键静默更新；首次打开如遇未公证提示，在「系统设置 → 隐私与安全性」点「仍要打开」或在终端执行 `xattr -cr /Applications/ERoast.app`）。

> [!TIP]
> 灵动岛与锁屏实时活动由内嵌的 `ERoastWidget.appex` 提供（不依赖 App Group 权限）。使用自签工具重签时，请勿勾选「移除扩展 / Remove Extensions」。

## 开发与构建

**macOS（Xcode + XcodeGen）**：

```sh
brew install xcodegen
xcodegen generate
open ERoast.xcodeproj

# 单元测试（任选可用的 iPhone 模拟器）
xcodebuild test -project ERoast.xcodeproj -scheme ERoast \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -only-testing:ERoastTests CODE_SIGNING_ALLOWED=NO
```

<details>
<summary>进阶：演示模式、Windows + WSL2 本地发布、CI</summary>

**演示模式**：不连蓝牙，用假数据填满指定页面。在 Xcode 的 *Scheme → Run → Arguments Passed On Launch* 中添加：

```text
--demo-screen roast
```

可选页面：`roast` / `following` / `empty` / `settings` / `curves` / `devices` / `records` / `record` / `editor`。

**Windows + WSL2 本地发布**（需要 WSL 中的 `omarchy-apple-dev` 与已登录的 `gh` CLI）：

```powershell
# 仅编译 Release 真机包并打包 IPA，不上传
node scripts/release-local.mjs --dry-run

# 编译打包、创建 GitHub Release，并更新 source 分支的自签源
node scripts/release-local.mjs --notes "本次更新说明"
```

**GitHub Actions**：[build.yml](.github/workflows/build.yml) 在 `pull_request` 时跑单元测试；`workflow_dispatch` 手动触发时额外生成演示模式截图与 IPA。

</details>

## 项目结构

| 路径 | 说明 |
| :--- | :--- |
| `ERoast/App/` | 应用入口、页面路由与 `eroast://` 深链处理 |
| `ERoast/Ble/` | CoreBluetooth 连接与读写队列、Modbus RTU 编解码、寄存器表 |
| `ERoast/Curve/` | 目标曲线模型、PCHIP 保形插值 / RDP 抽点引擎与 `.alog` 读写 |
| `ERoast/LiveActivity/` | 灵动岛共享状态模型、保形微曲线采样与实时活动控制器 |
| `ERoast/Roast/` | RoR 计算、自动风力 / 排豆状态机、烘焙记录与统计 |
| `ERoast/Store/` | 本地 JSON 持久化、用户设置、Coffee Hub 同步与 AI 报告 |
| `ERoast/UI/` | SwiftUI 页面、实时图表、横屏曲线编辑器与 iPad/Mac 宽屏工作台 |
| `ERoast/Support/` | `Info.plist`、`Info-macOS.plist`、跨平台桥接、方向锁定管理与演示数据 |
| `ERoastWidget/` | WidgetKit / ActivityKit 灵动岛与锁屏实时活动扩展 |
| `ERoastTests/` | Modbus 拆帧、`.alog` 解析、曲线算法、RoR、记录/自动化状态机与灵动岛快照单元测试 |
| `ERoastUITests/` | `.alog` 导入界面测试 |
| `scripts/` | 自签源生成（`build-source.mjs`）与本地发布（`release-local.mjs`） |

## 相关文档

- [硬件通讯协议](docs/eroast-protocol.md)：BLE 服务发现、Modbus RTU 帧格式、寄存器映射与控制序列
- [架构与开发计划](docs/eroast-ios-plan.md)：技术选型、视觉规范与演进规划

## 许可与致谢

<!-- TODO: 仓库尚无 LICENSE 文件，确定许可证后补充 -->
本仓库暂未附带开源许可证，复用代码前请先联系作者。

视觉风格参照 [brew-guide](https://github.com/Somno-25/brew-guide)，工程组织与自签源发布沿用 [BeanCard](https://github.com/Somno-25/beancard-native)。
