# ERoast iOS app 方案

> 目标：为 E-Meter / ERoast 烘豆机做一个原生 iOS app（SwiftUI），界面风格参照 brew-guide，工程与出包方式沿用 BeanCard。
> 协议见 `eroast-protocol.md`。本文的视觉数值全部取自 brew-guide 与 BeanCard 的源码。

## 1. 技术选型

| 项目 | 选择 | 理由 |
| --- | --- | --- |
| 语言 / 界面 | Swift + SwiftUI | 与 BeanCard 一致；协议部分是纯逻辑，好写单元测试 |
| 蓝牙 | CoreBluetooth | 系统自带，无需第三方库 |
| 最低系统 | iOS 17 | 与 BeanCard 相同（BeanCard 的本机 AI 功能才需要 iOS 26，本 app 不涉及） |
| 曲线图 | Swift Charts（系统框架） | iOS 16 起自带，样式可以完全按 brew-guide 的灰阶来画 |
| 数据存储 | 本地 JSON 文件 + `Codable` | 与 BeanCard 的 `StoreFile` 一致，便于导出和备份 |
| 工程 | XcodeGen（`project.yml`） | Windows 上没法用 Xcode，用文本描述工程 |
| 出包 | GitHub Actions（`macos-26`）→ 未签名 IPA → Sideloadly 自签 | 与 BeanCard 完全相同的流程 |
| 版本号 | 从 `project.yml` 的 `MARKETING_VERSION` 读取，构建号 = Actions 的 run_number | 同上 |

## 2. 视觉规范（brew-guide → SwiftUI）

brew-guide 是 Next.js + Tailwind 写的网页应用，用 Capacitor 打包成 iOS app；它的颜色全部是 Tailwind 的 `neutral` 灰阶。BeanCard 的 `Theme.swift` 已经把这套灰阶翻译成了 SwiftUI，可以直接复用。

### 2.1 颜色

| 用途 | 浅色 | 深色 | 来源 |
| --- | --- | --- | --- |
| 页面底色 | `#FAFAFA` | `#171717`（BeanCard 用 `#141414`） | brew-guide `--background`；`Theme.bg` |
| 浮层 / 抽屉表面 | `#FFFFFF` | `#171717`~`#1E1E1E` | `--card`；`Theme.panel2` |
| 轻灰底（次级按钮、标签底） | `#F2F2F2`~`#F5F5F5`（neutral-100） | `#262626`（neutral-800） | `Theme.panel` |
| 主文字 | `oklch(0.145)` ≈ `#0A0A0A`（BeanCard 用 `#1F1F1F`） | `#FAFAFA` | `--foreground`；`Theme.fg` |
| 次文字 | neutral-500 ≈ `#737373` | neutral-400 ≈ `#A3A3A3` | `Theme.fg2` |
| 三级文字 | neutral-400 ≈ `#A3A3A3` | neutral-500 ≈ `#737373` | `Theme.fg3` |
| 分隔线 | 黑 6.5% | 白 7.5% | `Theme.line`（0.5pt） |
| 主按钮 | `#171717`（neutral-900）+ 白字 | `#FFFFFF` + `#171717` 字 | brew-guide 按钮 `bg-neutral-900 … dark:bg-white` |
| 次按钮 | neutral-100 / neutral-800 | — | brew-guide 按钮 `bg-neutral-100` |
| 危险色 | `oklch(0.577 0.245 27)` ≈ `#E7000B` | `#F87171` | `--destructive`；`Theme.red` |

**规则**：整个界面只用灰阶。唯一例外是曲线——豆温、风温、目标曲线各需要一种颜色才能分得清，建议只给曲线线用色（例如豆温用 `Theme.accent` 棕色 `#8C5A2B`），其余保持灰阶；「停止」「排豆」这类会改变加热状态的按钮用 `Theme.red`。

### 2.2 字体与字号

- 系统字体（brew-guide 的字体栈以 `-apple-system` 结尾；在 iOS 上就是 SF / PingFang）。
- 正文 14pt（brew-guide 的 `text-sm`）；列表与说明 12–13pt；辅助文字 11–12pt；页面大标题约 24–28pt 半粗。
- 数字全部用等宽数字（`monospacedDigit()`），实时读数建议 40–48pt 细体。

### 2.3 形状与间距

- 圆角：按钮一律全圆角胶囊；卡片小圆角 8pt；缩略图 5pt；底部抽屉顶部 24pt。
- 不用阴影，不画粗边框，分隔靠 0.5pt 发丝线和留白。
- 间距按 8pt 网格：抽屉内边距 上 32 / 左右 24 / 下 24，按钮间距 12，按钮高约 44–48pt。

### 2.4 组件对照

| brew-guide 的写法 | iOS 对应 | 要点 |
| --- | --- | --- |
| 底部抽屉（Vaul，拖动关闭，圆角 24） | 自绘的底部弹层（`presentationDetents` 的圆角是系统固定的，想要 24pt 需要自绘） | 背景遮罩黑 50%，弹出动画 0.25 s |
| 胶囊按钮 | `Capsule` 填充 | 主按钮纯色，次按钮浅灰底；按下时缩到 0.96 |
| 只有下边线的输入框 | `TextField` 去掉默认样式，底部 0.5–1pt 线 | 聚焦时线颜色加深 |
| 文字标签（小胶囊，11pt） | 浅灰底胶囊文字 | 用于「已连接」「烘焙中」这类状态 |
| 纯文字标签页 | 自绘的文字标签 + 底部 1.5pt 深色指示线 | 不用系统分段控件 |
| 列表行 | 无边框，行间发丝线，右侧灰色数值 | 行高约 44pt |

## 3. 页面规划

### 3.1 连接页（设备）

- 顶部大标题「设备」；中间显示最近连接的设备（名称、信号强度），点击即连。
- 下方是搜索到的设备列表，只显示名字以 `E-Meter` 开头的设备。
- 右上角一个「温度计模式」开关：打开后只读不写。
- 状态用一行灰字说明：未连接 / 搜索中 / 连接中 / 已连接 · 数据 1 秒前。

### 3.2 烘焙页（核心）

```
┌──────────────────────────────────┐
│  09:41            E-Meter  ● 已连接 │
│                                  │
│        豆温            风温        │
│       198.4℃        212.0℃      │  ← 大号数字
│       12:35          RoR 18.2    │  ← 计时、升温率
│                                  │
│  ┌────────────────────────────┐  │
│  │  曲线图：豆温 / 风温 / 目标    │  │  ← 可拖动看某一秒的数值
│  │  一爆 ▲        排豆 ▲        │  │
│  └────────────────────────────┘  │
│                                  │
│   火力 65.0%   [-5] [+5]          │
│   风力 80.0%   [-1] [+1]          │
│                                  │
│  [ 启动 ] [ 投豆 ] [ 标记一爆 ] [ 停止 ] │
└──────────────────────────────────┘
```

- 四个动作按钮：「停止」用红色文字，并且要长按或二次确认；其余为浅灰胶囊。
- 点「火力 / 风力」的数字可以直接输入精确值。
- 「标记一爆 / 二爆 / 脱水」在一个小菜单里，标记后在曲线上打点，并显示发展时间与发展率。

### 3.3 记录页

- 每锅一条记录：日期、豆名、烘焙时长、一爆时间、出豆温度。
- 点进去看完整曲线和事件，可导出 `.alog`（与 Artisan 通用）。
- 可选：把某锅记录设为「曲线」，供下次载入跟随。

### 3.4 曲线页

- 曲线列表：导入 `.alog`、从记录生成、新建。
- 载入后在烘焙页叠加显示为目标虚线，投豆后每秒把目标温度写入 R9（PID 在机器端闭环）。

### 3.5 设置页

- 自动风力（触发豆温、起始风力、目标风力）
- 自动排豆（触发时间、触发豆温）
- PID 参数（P / I / D / 周期）、最低风力、热端功率上限
- 温度补偿（±30℃）
- 关于

## 4. 工程结构

```
eroast-ios/
├── project.yml                  # XcodeGen 配置（复制 BeanCard 的，改名和 bundle id）
├── .github/workflows/build.yml  # 复制 BeanCard 的 build-native.yml
├── ERoast/
│   ├── App/          ERoastApp.swift, RootView.swift（文字标签页）
│   ├── Ble/          ERoastCentral.swift（CoreBluetooth，参照 SupvanBLEPrinter 的结构）
│   │                 ModbusFrame.swift（CRC、组帧、拆帧、解析 —— 纯函数）
│   │                 RegisterMap.swift（寄存器编号、缩放、范围）
│   │                 ERoastClient.swift（轮询、写队列、超时重试）
│   ├── Roast/        RoastSession.swift（一锅的状态机：预热/烘焙/排豆）
│   │                 RoR.swift, Events.swift, CurveFollower.swift, AutoWind.swift, AutoDrop.swift
│   ├── Curve/        AlogReader.swift, AlogWriter.swift, RoastCurve.swift
│   ├── Store/        RoastStore.swift, StoreFile.swift, AppPreferences.swift
│   ├── UI/           Theme.swift（复制 BeanCard 的）, Components.swift
│   │                 DeviceView, RoastView, RoastChart, RecordListView, RecordDetailView,
│   │                 CurveListView, SettingsView, BottomSheet
│   ├── Support/      Info.plist
│   └── Assets.xcassets
└── ERoastTests/
    ├── ModbusFrameTests.swift     # CRC 已知值、组帧字节、拆帧、坏 CRC
    ├── AlogTests.swift            # 解析官方格式的 .alog
    ├── RoRTests.swift
    └── RegisterMapTests.swift     # 范围校验
```

`Info.plist` 需要加两项（BeanCard 没有）：`UIBackgroundModes = [bluetooth-central]`，让锁屏时还能继续记录；`NSBluetoothAlwaysUsageDescription` 写明用途。

## 5. 蓝牙层的写法（沿用 BeanCard 的结构）

- 一个 `@MainActor final class`，同时实现 `CBCentralManagerDelegate` 和 `CBPeripheralDelegate`；系统回调是 `nonisolated` 的，里面用 `Task { @MainActor in … }` 切回主线程。
- 扫描不带服务过滤（和 BeanCard 一样），在回调里按名字前缀 `E-Meter` 过滤。
- 连接后发现全部服务 → 按官方做法取 UUID 含 `FFF`/`FFE` 的服务，找不到就取第一个服务（实机的服务不是 FFE0） → 找出可写特征和可通知特征 → `setNotifyValue(true)`。iOS 会自动写 CCCD，不用自己处理 0x2902。
- 通知数据进一个环形缓冲，按「从站地址 1 → 功能码 → 长度 → CRC」拆帧。
- **轮询**：收到一帧应答后再发下一条请求（官方是 4 批 × 7 个寄存器，批间 200 ms）。后台模式下定时器不可靠，所以用「应答驱动」而不是 `Timer`。
- **写入**：写请求排队，逐条发 FC06 并等待回显应答，2000 ms 超时，最多重试 2 次；写入期间暂停轮询。
- 断开后把所有等待中的调用以错误结束（和 BeanCard 的 `cleanupConnection()` 相同）。

## 6. 安全约定

- 第一版默认只读。写指令放在「设置 → 允许控制设备」开关后面，打开时弹确认。
- 会改变加热状态的指令（启动、火力、停止、排豆）都要二次确认；「停止」例外——应该随时能点，且最好比其他按钮更容易点到。
- 写火力前确保风力不低于设定值（官方 app 没有这个保护，建议加上）。
- 断开连接时界面明确提示「蓝牙已断开，设备可能仍在加热」，不自动做任何操作。
- 蓝牙断开不会让机器停火，这一点在界面上要写清楚。

## 7. 分期计划

| 期 | 内容 | 验证方式 |
| --- | --- | --- |
| 1 | 工程骨架 + CI 出包；蓝牙连接与只读轮询；实时显示豆温 / 风温 / 计时 / 火力 / 风力 | 单元测试 + 用户真机：能连上、读数与机器面板一致 |
| 2 | 一锅的记录：实时曲线、事件标记、RoR、历史列表、导出 `.alog` | 真机烤一锅，导出的文件能在 Artisan 打开 |
| 3 | 控制：启动 / 投豆 / 停止 / 排豆、火力风力调节、PID 参数 | 真机逐项验证，每条指令看机器面板是否生效 |
| 4 | 载入 `.alog` 曲线跟随、自动风力、自动排豆 | 真机验证 |
| 5 | 曲线编辑器、细节打磨 | — |

第 1 期做完就能替代「看温度」的用途；第 3 期开始涉及加热控制，需要你在机器旁边逐项确认。
