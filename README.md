# 烘豆 ERoast

E-Meter / ERoast 烘豆机的原生 iOS 客户端（SwiftUI + CoreBluetooth）。界面风格参照 [brew-guide](https://github.com/Somno-25/brew-guide)，工程与出包方式沿用 [BeanCard](https://github.com/Somno-25/beancard-native)。

## 当前版本（0.3）

顶栏在「烘焙」和「记录」两个页面之间切换；设备、设置、目标曲线都是从底部弹出的面板。

烘焙页

- 实时显示豆温、计时、升温率、目标温度、火力、风力和曲线
- 连上后计时一开始走就自动记录。点一下就能标记脱水、一爆、一爆末、二爆、出豆，标记会画在曲线上；一爆之后显示发展时间和发展占比
- 「保存」写下豆名、重量和备注。烘完把计时清零，或连接断开时，这一锅会自动存进「记录」
- 「目标曲线」面板：导入 Artisan 的 `.alog` 文件、用一锅的记录生成曲线、选择要显示的曲线（在曲线上叠加成虚线）
- 跟随曲线：打开设置里的「允许向烘豆机发送指令」后，可以让烘豆机按选中的曲线走。app 打开机器的 PID，并按计时每秒写入目标温度；曲线走完自动关闭 PID

记录页

- 每一锅的曲线和统计：入豆/出豆温度、脱水、一爆、二爆、发展时间与占比、平均升温率
- 可以补填或修改豆名、重量、备注
- 导出成 Artisan `.alog`（可以在电脑版 Artisan 里打开）或 JSON；用一锅的记录生成目标曲线

**控制范围**：app 只会在你主动开始跟随曲线时写入目标温度和 PID 开关，其余时间只读取。启动、停止、投豆、排豆请在机器面板上操作。跟随途中断开蓝牙或退出 app，机器上的 PID 可能仍然开着。

## 安装

到 [Releases](../../releases) 下载 `ERoast-<版本>-unsigned.ipa`，用 Sideloadly 配合 Apple ID 自签安装（iOS 17 及以上）。

## 开发

工程由 XcodeGen 生成：

```sh
brew install xcodegen
xcodegen generate
open ERoast.xcodeproj
```

推送到 `main` 会触发 GitHub Actions：在 macOS 上编译、跑单元测试、出未签名的 IPA 并发布到 Releases。

## 文档

- [协议说明](docs/eroast-protocol.md)：蓝牙、Modbus 帧、寄存器表、控制指令
- [方案](docs/eroast-ios-plan.md)：选型、视觉规范、页面规划、分期计划
